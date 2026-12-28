//! A tree walker with explicit continuations for calls, loops and block scopes.
use crate::{
    arithmetic::{self, ResultValue},
    Diagnostic, DiagnosticKind, Program,
};
use infer::{
    hir::{BinOp, Expr, ExprKind as E, Function, Stmt, Type, UnOp},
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
    /// The module has no main function.
    MissingMain,
    /// The main function has parameters.
    InvalidMain,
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
            Self::MissingMain => "missing main function",
            Self::InvalidMain => "main must have no parameters",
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
    Binary(BinOp),
    ShortCircuit(BinOp, &'a Expr),
    Branch(&'a Expr, Option<&'a Expr>),
    Call(usize),
    Return,
    Loop(Option<&'a Expr>, &'a Expr),
    LoopTest(Option<&'a Expr>, &'a Expr),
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
    let functions: std::collections::HashMap<_, _> = program
        .module
        .functions
        .iter()
        .map(|f| (f.name.as_str(), f))
        .collect();
    let main = functions
        .get("main")
        .ok_or(runtime(RuntimeKind::MissingMain, TextRange::default()))?;
    if !main.params.is_empty() {
        return Err(runtime(RuntimeKind::InvalidMain, main.name_span));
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
                E::Integer(..) => frame.values.push(Value::Integer(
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
                    captures: frame.env.clone(),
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
                    if op.is_logical() {
                        frame.push(Task::ShortCircuit(*op, b), span);
                    } else {
                        frame.push(Task::Binary(*op), span);
                        frame.expr(b);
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
                Stmt::Store(p, e) => {
                    let E::Var(n) = &p.kind else {
                        return Err(error(RuntimeKind::InvalidValue));
                    };
                    frame.push(Task::Store(n), p.span);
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
                if let Some(cond) = c {
                    frame.push(Task::LoopTest(c, b), span);
                    frame.expr(cond);
                } else {
                    frame.push(
                        Task::LoopEnd(c, b, frame.env.len(), frame.values.len()),
                        span,
                    );
                    frame.expr(b);
                }
            }
            Task::LoopTest(c, b) => {
                if matches!(frame.pop(), Value::Bool(true)) {
                    frame.push(
                        Task::LoopEnd(c, b, frame.env.len(), frame.values.len()),
                        span,
                    );
                    frame.expr(b);
                } else {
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
                if a == (op == BinOp::Or) {
                    frame.values.push(Value::Bool(a));
                } else {
                    frame.expr(b);
                }
            }
            Task::Binary(op) => {
                let b = frame.pop();
                let a = frame.pop();
                let v = match (a, b) {
                    (Value::Integer(a), Value::Integer(b)) => {
                        match arithmetic::binary(op, a, b).map_err(error)? {
                            ResultValue::Number(n) => Value::Integer(n),
                            ResultValue::Bool(b) => Value::Bool(b),
                        }
                    }
                    (Value::Bool(a), Value::Bool(b)) => Value::Bool(op.compare(a.cmp(&b))),
                    (Value::Unit, Value::Unit) => {
                        Value::Bool(op.compare(std::cmp::Ordering::Equal))
                    }
                    _ => return Err(error(RuntimeKind::InvalidValue)),
                };
                frame.values.push(v);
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
