//! The original tree-walking evaluator, kept as an independent oracle for the bytecode VM.
//!
//! It resolves names by searching the environment at run time and computes integer bounds in
//! 128 bits, so it shares no evaluation code with `mutual::eval`. Keep it simple rather than
//! fast: its only job is to define what the VM must print and report.
use infer::{
    hir::{
        ArithOp, Arm, BinOp, Builtin, CmpOp, Expr, ExprKind as E, Function, LogicOp, Pattern,
        Shape, Stmt, Type, UnOp,
    },
    InferredType, IntTy,
};
use mutual::{eval::MAX_CALL_DEPTH, Diagnostic, DiagnosticKind, EntryKind, Program, RuntimeKind};
use std::{fmt, io::Write, rc::Rc};

use syntax::TextRange;

#[derive(Clone, Copy)]
struct Integer {
    ty: IntTy,
    value: i128,
}

mod arithmetic {
    use super::{ArithOp, Integer};
    use mutual::RuntimeKind::{self, DivisionByZero, InvalidShift, Overflow};

    pub(super) fn negate(n: Integer) -> Result<Integer, RuntimeKind> {
        binary(ArithOp::Sub, Integer { value: 0, ..n }, n)
    }

    pub(super) fn binary(
        op: ArithOp,
        left: Integer,
        right: Integer,
    ) -> Result<Integer, RuntimeKind> {
        use ArithOp::*;
        let Integer { ty, value: a } = left;
        let b = right.value;
        let modulus = 1i128 << ty.bits();
        let min = if ty.signed() { -modulus / 2 } else { 0 };
        let max = min + modulus - 1;
        let wrap = |v: i128| {
            let bits = v.rem_euclid(modulus);
            if bits > max {
                bits - modulus
            } else {
                bits
            }
        };
        let value = match op {
            Add => a + b,
            Sub => a - b,
            Mul => a.checked_mul(b).ok_or(Overflow)?,
            WrappingAdd => wrap(a + b),
            WrappingSub => wrap(a - b),
            WrappingMul => wrap(a.wrapping_mul(b)),
            SaturatingAdd => (a + b).clamp(min, max),
            SaturatingSub => (a - b).clamp(min, max),
            Div | Rem if b == 0 => return Err(DivisionByZero),
            Div | Rem if ty.signed() && a == min && b == -1 => return Err(Overflow),
            Div => a / b,
            Rem => a % b,
            Shl | Shr if !(0..i128::from(ty.bits())).contains(&b) => return Err(InvalidShift),
            Shl => wrap(a << b),
            Shr => a >> b,
            BitAnd => a & b,
            BitOr => a | b,
            BitXor => a ^ b,
        };
        if !(min..=max).contains(&value) {
            return Err(Overflow);
        }
        Ok(Integer { ty, value })
    }
}

fn runtime(kind: RuntimeKind, span: TextRange) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Runtime(kind), span, kind.to_string())
}

type Env<'a> = Vec<(&'a str, Option<Value<'a>>)>;
struct Closure<'a> {
    params: &'a [(String, Option<Type>)],
    body: &'a Expr,
    captures: Env<'a>,
}
impl Drop for Closure<'_> {
    fn drop(&mut self) {
        // A chain of captured functions can outlive all its call frames.
        let mut pending = std::mem::take(&mut self.captures);
        while let Some((_, value)) = pending.pop() {
            if let Some(Value::Closure(child)) = value {
                if let Ok(mut child) = Rc::try_unwrap(child) {
                    pending.append(&mut child.captures);
                }
            }
        }
    }
}

#[derive(Clone)]
enum Value<'a> {
    Product(&'a Shape, Vec<Value<'a>>),
    Integer(Integer),
    Bool(bool),
    Unit,
    Function(&'a Function),
    Closure(Rc<Closure<'a>>),
    Builtin(Builtin),
}

impl fmt::Display for Value<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Product(s, vs) => s.display(vs, f, |v| match v {
                Value::Product(s, vs) => Some((*s, vs)),
                _ => None,
            }),
            Self::Integer(n) => n.value.fmt(f),
            Self::Bool(b) => b.fmt(f),
            Self::Unit => f.write_str("()"),
            _ => f.write_str("<fn>"),
        }
    }
}

enum Task<'a> {
    Make(&'a Shape, &'a [(usize, Expr)]),
    Field(usize),
    Choose(&'a [Arm]),
    Guard(Value<'a>, &'a [Arm], &'a Expr, usize),
    Destructure(&'a Pattern),
    Expr(&'a Expr),
    Stmt(&'a Stmt),
    Drop,
    Unit,
    Scope(usize),
    Bind(&'a str),
    Store(&'a str, Vec<usize>),
    Unary(UnOp),
    Arith(ArithOp),
    Cmp(CmpOp),
    ShortCircuit(LogicOp, &'a Expr),
    Branch(&'a Expr, Option<&'a Expr>),
    Call(usize),
    Return,
    Loop(&'a Expr),
    LoopEnd(&'a Expr, usize, usize),
}

struct Frame<'a> {
    env: Env<'a>,
    todo: Vec<(Task<'a>, TextRange)>,
    values: Vec<Value<'a>>,
}
impl<'a> Frame<'a> {
    fn new(body: &'a Expr, env: Env<'a>) -> Self {
        Self {
            env,
            todo: vec![(Task::Expr(body), body.span)],
            values: Vec::new(),
        }
    }

    fn lookup(&mut self, name: &str) -> Option<&mut Option<Value<'a>>> {
        self.env
            .iter_mut()
            .rev()
            .find(|(n, _)| *n == name)
            .map(|(_, v)| v)
    }

    fn push(&mut self, t: Task<'a>, s: TextRange) {
        self.todo.push((t, s));
    }

    fn expr(&mut self, e: &'a Expr) {
        self.push(Task::Expr(e), e.span);
    }

    fn pop(&mut self) -> Value<'a> {
        self.values.pop().expect("scheduled operand")
    }
}

/// Runs main and writes its output to the supplied writer.
pub fn eval(program: &Program, out: &mut dyn Write) -> Result<(), Diagnostic> {
    let functions: std::collections::HashMap<_, _> = program
        .module()
        .functions
        .iter()
        .map(|f| (f.name.as_str(), f))
        .collect();
    let main = functions.get("main").ok_or_else(|| {
        Diagnostic::new(
            DiagnosticKind::Entry(EntryKind::MissingMain),
            None,
            "missing main function",
        )
    })?;
    if !main.params.is_empty() {
        return Err(Diagnostic::new(
            DiagnosticKind::Entry(EntryKind::InvalidMain),
            main.name_span,
            "main must have no parameters",
        ));
    }
    let mut frames = vec![Frame::new(&main.body, Vec::new())];
    loop {
        let depth = frames.len();
        let frame = frames.last_mut().expect("active main");
        let Some((task, span)) = frame.todo.pop() else {
            let value = frame.pop();
            frames.pop();
            if let Some(caller) = frames.last_mut() {
                caller.values.push(value);
                continue;
            }
            if !matches!(&main.result, Some(Type::Unit)) {
                writeln!(out, "{value}")
                    .map_err(|_| runtime(RuntimeKind::Output, main.body.span))?;
            }
            return Ok(());
        };
        let error = |kind| runtime(kind, span);
        match task {
            Task::Expr(e) => match &e.kind {
                E::Integer { value, .. } => {
                    let (Some(value), Some(InferredType::Integer(ty))) =
                        (value, program.type_at(e.id))
                    else {
                        return Err(error(RuntimeKind::InvalidValue));
                    };
                    frame.values.push(Value::Integer(Integer {
                        value: *value,
                        ty: *ty,
                    }));
                }
                E::Bool(b) => frame.values.push(Value::Bool(*b)),
                E::Unit => frame.values.push(Value::Unit),
                E::Var(n) => {
                    let value = if let Some(target) = program.target(e.id) {
                        Value::Function(&program.module().functions[target])
                    } else if let Some(v) = frame.lookup(n) {
                        v.clone().ok_or_else(|| error(RuntimeKind::Uninitialized))?
                    } else if let Some(f) = functions.get(n.as_str()) {
                        Value::Function(f)
                    } else if let Some(builtin) = Builtin::named(n) {
                        Value::Builtin(builtin)
                    } else {
                        return Err(error(RuntimeKind::InvalidValue));
                    };
                    frame.values.push(value);
                }
                E::Lam {
                    params,
                    captures,
                    body,
                } => {
                    let captures = captures
                        .iter()
                        .map(|n| {
                            (
                                n.as_str(),
                                frame.lookup(n).expect("checked free local").clone(),
                            )
                        })
                        .collect();
                    frame.values.push(Value::Closure(Rc::new(Closure {
                        params,
                        body,
                        captures,
                    })));
                }
                E::Make(s, args) => {
                    frame.push(Task::Make(s, args), span);
                    for (_, a) in args.iter().rev() {
                        frame.expr(a);
                    }
                }
                E::For(_) | E::Index { .. } | E::Repeat { .. } | E::Deref(_) | E::Borrow(..) => {
                    unreachable!("views and arrays are outside the differential generator")
                }
                E::Field(x, _) => {
                    frame.push(Task::Field(program.field_index(e.id)), span);
                    frame.expr(x);
                }
                E::Match(x, arms) => {
                    frame.push(Task::Choose(arms), span);
                    frame.expr(x);
                }
                E::Method(_, args, _) => {
                    frame.values.push(Value::Function(
                        &program.module().functions[program.target(e.id).unwrap()],
                    ));
                    frame.push(Task::Call(args.len()), span);
                    for a in args.iter().rev() {
                        frame.expr(a);
                    }
                }
                E::App(f, args) => {
                    frame.push(Task::Call(args.len()), span);
                    for a in args.iter().rev() {
                        frame.expr(a);
                    }
                    frame.expr(f);
                }
                E::Ann(..) => unreachable!("checked bodies have no type annotations"),
                E::Block(stmts, tail) => {
                    frame.push(Task::Scope(frame.env.len()), span);
                    if let Some(t) = tail {
                        frame.expr(t);
                    } else {
                        frame.push(Task::Unit, span);
                    }
                    for s in stmts.iter().rev() {
                        frame.push(Task::Stmt(s), span);
                    }
                }
                E::If(c, y, n) => {
                    frame.push(Task::Branch(y, n.as_deref()), span);
                    frame.expr(c);
                }
                E::Loop(b) => frame.push(Task::Loop(b), span),
                E::Break | E::Continue => {
                    while let Some((task, s)) = frame.todo.pop() {
                        if let Task::LoopEnd(b, env, values) = task {
                            frame.env.truncate(env);
                            frame.values.truncate(values);
                            if matches!(e.kind, E::Continue) {
                                frame.push(Task::Loop(b), s);
                            } else {
                                frame.values.push(Value::Unit);
                            }
                            break;
                        }
                    }
                }
                E::Return(v) => {
                    frame.push(Task::Return, span);
                    if let Some(v) = v {
                        frame.expr(v);
                    } else {
                        frame.push(Task::Unit, span);
                    }
                }
                E::Unary(op, x) => {
                    frame.push(Task::Unary(*op), span);
                    frame.expr(x);
                }
                E::Binary(op, a, b) => {
                    match op {
                        BinOp::Logic(op) => frame.push(Task::ShortCircuit(*op, b), span),
                        BinOp::Cmp(op) => {
                            frame.push(Task::Cmp(*op), span);
                            frame.expr(b);
                        }
                        BinOp::Arith(op) => {
                            frame.push(Task::Arith(*op), span);
                            frame.expr(b);
                        }
                    }
                    frame.expr(a);
                }
            },
            Task::Stmt(s) => match s {
                Stmt::Expr(e) => {
                    frame.push(Task::Drop, span);
                    frame.expr(e);
                }
                Stmt::Bind(n, _, e) => {
                    frame.push(Task::Bind(n), span);
                    frame.expr(e);
                }
                Stmt::Declare(n, _) => frame.env.push((n, None)),
                Stmt::Destructure(p, span, _, e) => {
                    frame.push(Task::Destructure(p), *span);
                    frame.expr(e);
                }
                Stmt::Store(place, op, e) => {
                    let mut base = place;
                    let mut path = Vec::new();
                    while let E::Field(x, _) = &base.kind {
                        path.push(program.field_index(base.id));
                        base = x;
                    }
                    let E::Var(name) = &base.kind else {
                        unreachable!("generator emits local and field stores")
                    };
                    path.reverse();
                    frame.push(Task::Store(name, path), base.span);
                    if let Some((op, span)) = op {
                        frame.push(Task::Arith(*op), *span);
                        frame.expr(e);
                        frame.expr(place);
                    } else {
                        frame.expr(e);
                    }
                }
            },
            Task::Bind(n) => {
                let v = frame.pop();
                frame.env.push((n, Some(v)));
            }
            Task::Store(n, path) => {
                let v = frame.pop();
                let slot = frame
                    .lookup(n)
                    .ok_or_else(|| error(RuntimeKind::InvalidValue))?;
                if path.is_empty() {
                    *slot = Some(v);
                    continue;
                }
                let mut field = slot
                    .as_mut()
                    .ok_or_else(|| error(RuntimeKind::Uninitialized))?;
                for i in path {
                    let Value::Product(_, vs) = field else {
                        return Err(error(RuntimeKind::InvalidValue));
                    };
                    field = &mut vs[i];
                }
                *field = v;
            }
            Task::Make(s, args) => {
                let mut values = vec![Value::Unit; args.len()];
                for (i, _) in args.iter().rev() {
                    values[*i] = frame.pop();
                }
                frame.values.push(Value::Product(s, values));
            }
            Task::Field(i) => {
                let Value::Product(_, vs) = frame.pop() else {
                    return Err(error(RuntimeKind::InvalidValue));
                };
                frame.values.push(vs.into_iter().nth(i).unwrap());
            }
            Task::Destructure(p) => {
                let v = frame.pop();
                if !bind(p, &v, &mut frame.env) {
                    return Err(error(RuntimeKind::InvalidValue));
                }
            }
            Task::Choose(arms) => {
                let v = frame.pop();
                let scope = frame.env.len();
                let mut rest = arms;
                loop {
                    let Some((Arm(p, g, b), later)) = rest.split_first() else {
                        return Err(error(RuntimeKind::InvalidValue));
                    };
                    if bind(p, &v, &mut frame.env) {
                        if let Some(g) = g {
                            frame.push(Task::Guard(v, later, b, scope), span);
                            frame.expr(g);
                        } else {
                            frame.push(Task::Scope(scope), span);
                            frame.expr(b);
                        }
                        break;
                    }
                    frame.env.truncate(scope);
                    rest = later;
                }
            }
            Task::Guard(v, later, b, scope) => {
                if matches!(frame.pop(), Value::Bool(true)) {
                    frame.push(Task::Scope(scope), span);
                    frame.expr(b);
                    continue;
                }
                frame.env.truncate(scope);
                frame.values.push(v);
                frame.push(Task::Choose(later), span);
            }
            Task::Scope(len) => frame.env.truncate(len),
            Task::Drop => {
                frame.pop();
            }
            Task::Unit => frame.values.push(Value::Unit),
            Task::Return => frame.todo.clear(),
            Task::Branch(y, n) => match frame.pop() {
                Value::Bool(true) => frame.expr(y),
                Value::Bool(false) => {
                    if let Some(e) = n {
                        frame.expr(e);
                    } else {
                        frame.values.push(Value::Unit);
                    }
                }
                _ => return Err(error(RuntimeKind::InvalidValue)),
            },
            Task::Loop(b) => {
                frame.push(Task::LoopEnd(b, frame.env.len(), frame.values.len()), span);
                frame.expr(b);
            }
            Task::LoopEnd(b, _, _) => {
                frame.pop();
                frame.push(Task::Loop(b), span);
            }
            Task::Unary(op) => {
                let v = match (op, frame.pop()) {
                    (UnOp::Not, Value::Bool(b)) => Value::Bool(!b),
                    (UnOp::Neg, Value::Integer(n)) => {
                        Value::Integer(arithmetic::negate(n).map_err(error)?)
                    }
                    _ => return Err(error(RuntimeKind::InvalidValue)),
                };
                frame.values.push(v);
            }
            Task::ShortCircuit(op, b) => {
                let Value::Bool(a) = frame.pop() else {
                    return Err(error(RuntimeKind::InvalidValue));
                };
                if a == (op == LogicOp::Or) {
                    frame.values.push(Value::Bool(a));
                } else {
                    frame.expr(b);
                }
            }
            Task::Arith(op) => {
                let right = frame.pop();
                let (Value::Integer(a), Value::Integer(b)) = (frame.pop(), right) else {
                    return Err(error(RuntimeKind::InvalidValue));
                };
                frame
                    .values
                    .push(Value::Integer(arithmetic::binary(op, a, b).map_err(error)?));
            }
            Task::Cmp(op) => {
                let right = frame.pop();
                let order = match (frame.pop(), right) {
                    (Value::Integer(a), Value::Integer(b)) => a.value.cmp(&b.value),
                    (Value::Bool(a), Value::Bool(b)) => a.cmp(&b),
                    (Value::Unit, Value::Unit) => std::cmp::Ordering::Equal,
                    _ => return Err(error(RuntimeKind::InvalidValue)),
                };
                frame.values.push(Value::Bool(op.compare(order)));
            }
            Task::Call(n) => {
                let args = frame.values.split_off(frame.values.len() - n);
                let callee = frame.pop();
                let next = match callee {
                    Value::Builtin(Builtin::Box) => {
                        frame.values.push(Value::Product(&Shape::Box, args));
                        continue;
                    }
                    Value::Builtin(Builtin::Unbox) => {
                        let Some(Value::Product(Shape::Box, mut values)) = args.into_iter().next()
                        else {
                            return Err(error(RuntimeKind::InvalidValue));
                        };
                        frame.values.push(values.pop().unwrap());
                        continue;
                    }
                    Value::Builtin(Builtin::Print) => {
                        writeln!(out, "{}", args[0]).map_err(|_| error(RuntimeKind::Output))?;
                        frame.values.push(Value::Unit);
                        continue;
                    }
                    Value::Builtin(Builtin::Panic) => return Err(error(RuntimeKind::Panic)),
                    Value::Function(f) => Frame::new(
                        &f.body,
                        f.params
                            .iter()
                            .zip(args)
                            .map(|((n, _), v)| (n.as_str(), Some(v)))
                            .collect(),
                    ),
                    Value::Closure(c) => {
                        let mut env = c.captures.clone();
                        env.extend(
                            c.params
                                .iter()
                                .zip(args)
                                .map(|((n, _), v)| (n.as_str(), Some(v))),
                        );
                        Frame::new(c.body, env)
                    }
                    _ => return Err(error(RuntimeKind::InvalidValue)),
                };
                if depth >= MAX_CALL_DEPTH {
                    return Err(error(RuntimeKind::StackOverflow));
                }
                frames.push(next);
            }
        }
    }
}

fn bind<'a>(p: &'a Pattern, v: &Value<'a>, env: &mut Env<'a>) -> bool {
    match p {
        Pattern::Any(n) => {
            if let Some(n) = n {
                env.push((n, Some(v.clone())));
            }
            true
        }
        Pattern::Discard(..) => true,
        Pattern::Unit(_) => matches!(v, Value::Unit),
        Pattern::Integer(n, ..) => matches!(v,Value::Integer(i) if i.value==*n),
        Pattern::Bool(b, _) => matches!(v,Value::Bool(i) if i==b),
        Pattern::Product(shape, ps, _) => {
            matches!(v,Value::Product(s,vs) if *s==shape && ps.iter().zip(vs).all(|(p,v)|bind(p,v,env)))
        }
    }
}
