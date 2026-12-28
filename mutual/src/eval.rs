//! A tree walker with explicit continuations for calls, loops and block scopes.
use crate::{arithmetic, Diagnostic, DiagnosticKind, EntryKind, Program};
use infer::{
    hir::{ArithOp, BinOp, CmpOp, Expr, ExprKind as E, Function, LogicOp, Place, Stmt, Type, UnOp},
    integer::Integer,
};
use std::{fmt, io::Write, rc::Rc};
use syntax::TextRange;

// Bound guest recursion independently of the host thread's stack size.
const MAX_CALL_DEPTH: usize = 10_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
/// Classifies an error raised during evaluation.
pub enum RuntimeKind {
    /// An arithmetic result exceeds its machine type.
    Overflow,
    /// The divisor is zero.
    DivisionByZero,
    /// The shift count exceeds its permitted range.
    InvalidShift,
    /// Guest calls exceed the execution depth limit.
    StackOverflow,
    /// A local has not been initialized.
    Uninitialized,
    /// A value is invalid for the operation.
    InvalidValue,
    /// The output writer returned an error.
    Output,
}

impl fmt::Display for RuntimeKind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Overflow => "integer overflow",
            Self::DivisionByZero => "division by zero",
            Self::InvalidShift => "shift amount is outside the integer width",
            Self::StackOverflow => "call depth limit exceeded",
            Self::Uninitialized => "read of an uninitialized local",
            Self::InvalidValue => "unexpected value",
            Self::Output => "failed to write output",
        })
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
    Loop(Option<&'a Expr>, &'a Expr),
    LoopTest(&'a Expr),
    LoopEnd(Option<&'a Expr>, &'a Expr, usize, usize),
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
    let (main, value) = eval_main(program, out)?;
    if !matches!(&main.result, Type::Unit) {
        writeln!(out, "{value}").map_err(|_| runtime(RuntimeKind::Output, main.body.span))?;
    }
    Ok(())
}

fn eval_main<'a>(
    program: &'a Program,
    out: &mut dyn Write,
) -> Result<(&'a Function, Value<'a>), Diagnostic> {
    let functions: std::collections::HashMap<_, _> = program
        .module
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
            return Ok((main, value));
        };
        let error = |kind| runtime(kind, span);
        match task {
            Task::Expr(e) => match &e.kind {
                E::Integer { .. } => frame.values.push(Value::Integer(
                    program
                        .types
                        .literal(e.id)
                        .ok_or_else(|| error(RuntimeKind::InvalidValue))?,
                )),
                E::Bool(b) => frame.values.push(Value::Bool(*b)),
                E::Unit => frame.values.push(Value::Unit),
                E::Var(n) => {
                    let value =
                        if let Some((_, v)) = frame.env.iter().rev().find(|(name, _)| *name == n) {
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
                E::Lam(params, body) => frame.values.push(Value::Closure(Rc::new(Closure {
                    params,
                    body,
                    captures: program
                        .types
                        .captures(e.id)
                        .iter()
                        .map(|n| {
                            frame
                                .env
                                .iter()
                                .rev()
                                .find(|(name, _)| *name == n)
                                .expect("checked free local")
                                .clone()
                        })
                        .collect(),
                }))),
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
                E::While(c, b) => frame.push(Task::Loop(Some(c), b), span),
                E::Loop(b) => frame.push(Task::Loop(None, b), span),
                E::Break | E::Continue => {
                    while let Some((task, s)) = frame.todo.pop() {
                        if let Task::LoopEnd(c, b, env, values) = task {
                            frame.env.truncate(env);
                            frame.values.truncate(values);
                            if matches!(e.kind, E::Continue) {
                                frame.push(Task::Loop(c, b), s);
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
                let slot = frame
                    .env
                    .iter_mut()
                    .rev()
                    .find(|(name, _)| *name == n)
                    .ok_or_else(|| error(RuntimeKind::InvalidValue))?;
                slot.1 = Some(v);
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
            Task::Loop(c, b) => {
                frame.push(
                    Task::LoopEnd(c, b, frame.env.len(), frame.values.len()),
                    span,
                );

                if let Some(cond) = c {
                    frame.push(Task::LoopTest(b), span);
                    frame.expr(cond);
                } else {
                    frame.expr(b);
                }
            }
            Task::LoopTest(b) => {
                if matches!(frame.pop(), Value::Bool(true)) {
                    frame.expr(b);
                } else {
                    frame.todo.pop().expect("loop boundary");
                    frame.values.push(Value::Unit);
                }
            }
            Task::LoopEnd(c, b, _, _) => {
                frame.pop();
                frame.push(Task::Loop(c, b), span);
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replacing_closures_only_retains_the_free_binding() {
        let program = crate::check(
            "fn main() -> () -> u8 {
            mut f = () -> 0u8; x = false; mut i = 0u8;
            while i < 10 { x = i; f := () -> x; i := i + 1 }; f
        }",
        )
        .unwrap();
        let (_, Value::Closure(last)) = eval_main(&program, &mut Vec::new()).unwrap() else {
            panic!()
        };
        assert_eq!(last.captures.len(), 1);
        assert_eq!(last.captures[0].0, "x");
        assert_eq!(last.captures[0].1.as_ref().unwrap().to_string(), "9");
    }
}
