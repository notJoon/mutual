//! The original tree-walking evaluator, kept as an independent oracle for the bytecode VM.
//!
//! It resolves names by searching the environment at run time and computes integer bounds in
//! 128 bits, so it shares no evaluation code with `mutual::eval`. Keep it simple rather than
//! fast: its only job is to define what the VM must print and report.
use infer::{
    hir::{ArithOp, BinOp, CmpOp, Expr, ExprKind as E, Function, LogicOp, Place, Stmt, Type, UnOp},
    integer::Integer,
};
use mutual::{Diagnostic, DiagnosticKind, EntryKind, Program, RuntimeKind};
use std::{fmt, io::Write, rc::Rc};

mod arithmetic {
    use infer::{hir::ArithOp, integer::Integer};
    use mutual::RuntimeKind::{self, DivisionByZero, InvalidShift, Overflow};

    pub(crate) fn negate(n: Integer) -> Result<Integer, RuntimeKind> {
        binary(ArithOp::Sub, Integer::new(n.ty(), 0).expect("zero fits"), n)
    }

    pub(crate) fn binary(
        op: ArithOp,
        left: Integer,
        right: Integer,
    ) -> Result<Integer, RuntimeKind> {
        use ArithOp::*;
        let ty = left.ty();
        debug_assert_eq!(ty, right.ty());
        let (min, max) = ty.bounds().into_inner();
        macro_rules! calculate {
            ($native:ty) => {{
                let (a, b) = (left.bits() as $native, right.bits() as $native);
                let (min, max) = (min as $native, max as $native);
                let checked =
                    |v: Option<$native>| v.filter(|n| (min..=max).contains(n)).ok_or(Overflow);
                match op {
                    Add => checked(a.checked_add(b))?,
                    Sub => checked(a.checked_sub(b))?,
                    Mul => checked(a.checked_mul(b))?,
                    WrappingAdd => a.wrapping_add(b),
                    WrappingSub => a.wrapping_sub(b),
                    WrappingMul => a.wrapping_mul(b),
                    SaturatingAdd => a.saturating_add(b).clamp(min, max),
                    SaturatingSub => a.saturating_sub(b).clamp(min, max),
                    Div | Rem if b == 0 => return Err(DivisionByZero),
                    Div | Rem if ty.signed() && a == min && b as i64 == -1 => return Err(Overflow),
                    Div => a / b,
                    Rem => a % b,
                    Shl | Shr if b as u64 >= u64::from(ty.bits()) => return Err(InvalidShift),
                    Shl => a << b,
                    Shr => a >> b,
                    BitAnd => a & b,
                    BitOr => a | b,
                    BitXor => a ^ b,
                }
            }};
        }
        let bits = if ty.signed() {
            calculate!(i64) as u64
        } else {
            calculate!(u64)
        };
        // Wrap in 128 bits instead of sharing the VM's shift-based `Integer::from_bits`.
        Ok(Integer::new(ty, ty.wrap(i128::from(bits))).expect("wrapped into range"))
    }
}
use syntax::TextRange;

// Bound guest recursion independently of the host thread's stack size.
const MAX_CALL_DEPTH: usize = 10_000;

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
    Integer(Integer),
    Bool(bool),
    Unit,
    Function(&'a Function),
    Closure(Rc<Closure<'a>>),
    Print,
}
const _: () = assert!(std::mem::size_of::<Value>() <= 16);

impl fmt::Display for Value<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Integer(n) => n.value().fmt(f),
            Self::Bool(b) => b.fmt(f),
            Self::Unit => f.write_str("()"),
            _ => f.write_str("<fn>"),
        }
    }
}

enum Task<'a> {
    Expr(&'a Expr),
    Stmt(&'a Stmt),
    Drop,
    Unit,
    Scope(usize),
    Bind(&'a str),
    Store(&'a str),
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
            if !matches!(&main.result, Type::Unit) {
                writeln!(out, "{value}")
                    .map_err(|_| runtime(RuntimeKind::Output, main.body.span))?;
            }
            return Ok(());
        };
        let error = |kind| runtime(kind, span);
        match task {
            Task::Expr(e) => match &e.kind {
                E::Integer { .. } => frame.values.push(Value::Integer(
                    program
                        .literal(e.id)
                        .ok_or_else(|| error(RuntimeKind::InvalidValue))?,
                )),
                E::Bool(b) => frame.values.push(Value::Bool(*b)),
                E::Unit => frame.values.push(Value::Unit),
                E::Var(n) => {
                    let value = if let Some(v) = frame.lookup(n) {
                        v.clone().ok_or_else(|| error(RuntimeKind::Uninitialized))?
                    } else if let Some(f) = functions.get(n.as_str()) {
                        Value::Function(f)
                    } else if n == "print" {
                        Value::Print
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
                E::App(f, args) => {
                    frame.push(Task::Call(args.len()), span);
                    for a in args.iter().rev() {
                        frame.expr(a);
                    }
                    frame.expr(f);
                }
                E::Ann(e, _) => frame.expr(e),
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
                Stmt::Store(Place::Var { name, span }, e) => {
                    frame.push(Task::Store(name), *span);
                    frame.expr(e);
                }
            },
            Task::Bind(n) => {
                let v = frame.pop();
                frame.env.push((n, Some(v)));
            }
            Task::Store(n) => {
                let v = frame.pop();
                *frame
                    .lookup(n)
                    .ok_or_else(|| error(RuntimeKind::InvalidValue))? = Some(v);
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
                    (Value::Integer(a), Value::Integer(b)) => a.value().cmp(&b.value()),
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
                    Value::Print => {
                        writeln!(out, "{}", args[0]).map_err(|_| error(RuntimeKind::Output))?;
                        frame.values.push(Value::Unit);
                        continue;
                    }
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
