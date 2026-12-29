//! Compiles checked functions to register bytecode, then runs it with an explicit call stack.
//!
//! Every local lives in a fixed register of its frame, so reads need no name lookup. Frames
//! share one value stack: a callee's registers start right after its callee slot, where the
//! caller placed the arguments, and the result replaces the callee slot.
use crate::{arithmetic, Diagnostic, DiagnosticKind, EntryKind, Program};
use infer::{
    hir::{
        ArithOp, Arm, BinOp, Builtin, CmpOp, Expr, ExprKind as E, Function, LogicOp, Pattern,
        Place, Shape, Stmt, Type, UnOp,
    },
    integer::Integer,
    InferredType,
};
use std::{cmp::Ordering, collections::BTreeSet, fmt, io::Write, rc::Rc};
use syntax::TextRange;

/// Maximum number of simultaneously active guest frames, including main.
pub const MAX_CALL_DEPTH: usize = 10_000;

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

#[cold]
#[inline(never)]
fn runtime(kind: RuntimeKind, span: TextRange) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Runtime(kind), span, kind.to_string())
}

// Most lambdas capture few locals, so they share the closure's allocation.
const INLINE_CAPTURES: usize = 3;

struct Closure {
    code: u32,
    len: usize,
    inline: [Value; INLINE_CAPTURES],
    spill: Box<[Value]>,
}

impl Closure {
    fn new(code: u32, mut captures: impl ExactSizeIterator<Item = Value>) -> Self {
        #[cfg(test)]
        probe::closure_created();
        let len = captures.len();
        let inline = std::array::from_fn(|_| captures.next().unwrap_or(Value::Unit));
        Self {
            code,
            len,
            inline,
            spill: captures.collect(),
        }
    }

    fn capture(&self, i: usize) -> &Value {
        match i.checked_sub(INLINE_CAPTURES) {
            None => &self.inline[i],
            Some(i) => &self.spill[i],
        }
    }

    fn take_children(&mut self, pending: &mut Vec<Value>) {
        for value in self.inline.iter_mut().chain(self.spill.iter_mut()) {
            if matches!(value, Value::Closure(_) | Value::Product(_)) {
                pending.push(std::mem::replace(value, Value::Unit));
            }
        }
    }
}

impl Drop for Closure {
    fn drop(&mut self) {
        #[cfg(test)]
        probe::closure_dropped();
        let mut pending = Vec::new();
        self.take_children(&mut pending);
        drop_values(pending);
    }
}

#[derive(Clone)]
struct Product {
    shape: Rc<Shape>,
    fields: Vec<Value>,
}

impl Drop for Product {
    fn drop(&mut self) {
        drop_values(std::mem::take(&mut self.fields));
    }
}

// Data and closures can contain each other to arbitrary depth.
fn drop_values(mut pending: Vec<Value>) {
    while let Some(value) = pending.pop() {
        match value {
            Value::Closure(c) => {
                if let Ok(mut c) = Rc::try_unwrap(c) {
                    c.take_children(&mut pending);
                }
            }
            Value::Product(p) => {
                if let Ok(mut p) = Rc::try_unwrap(p) {
                    pending.append(&mut p.fields);
                }
            }
            _ => {}
        }
    }
}

#[derive(Clone)]
enum Value {
    Product(Rc<Product>),
    Integer(Integer),
    Bool(bool),
    Unit,
    // xxx: 현재 Uninit, Check, Clear로 실행 중 초기화를 검사한다. 정적 초기화 분석은 CFG 단계에서 다룬다.
    /// A declared local that has not been assigned yet.
    Uninit,
    Function(u32),
    Closure(Rc<Closure>),
    Builtin(Builtin),
}
const _: () = assert!(std::mem::size_of::<Value>() <= 16);

impl fmt::Display for Value {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Integer(n) => n.value().fmt(f),
            Self::Bool(b) => b.fmt(f),
            Self::Product(p) => p.shape.display(&p.fields, f, |v| match v {
                Value::Product(p) => Some((&p.shape, &p.fields)),
                _ => None,
            }),
            Self::Unit => f.write_str("()"),
            _ => f.write_str("<fn>"),
        }
    }
}

fn order(a: &Value, b: &Value) -> Option<Ordering> {
    Some(match (a, b) {
        (Value::Integer(a), Value::Integer(b)) => a.cmp(b),
        (Value::Bool(a), Value::Bool(b)) => a.cmp(b),
        (Value::Unit, Value::Unit) => Ordering::Equal,
        _ => return None,
    })
}

/// A frame-relative register.
type Reg = u32;

/// One instruction: destination first, then sources, then any jump target.
#[derive(Clone, Copy, Debug)]
enum Op {
    Make(Reg, Reg, u32, u32),
    Field(Reg, Reg, usize),
    Matches(Reg, Reg, u32),
    StorePath(Reg, Reg, u32),
    Int(Reg, Integer),
    Bool(Reg, bool),
    Unit(Reg),
    Function(Reg, u32),
    Builtin(Reg, Builtin),
    Closure(Reg, u32),
    /// Raises an error that only occurs when the code runs.
    Fail(RuntimeKind),
    Move(Reg, Reg),
    /// Reads a local only to report whether it is initialized.
    Check(Reg),
    Clear(Reg),
    Jump(u32),
    /// Jumps when the Boolean register equals the flag.
    JumpIf(Reg, bool, u32),
    Unary(UnOp, Reg, Reg),
    Arith(ArithOp, Reg, Reg, Reg),
    ArithImm(ArithOp, Reg, Reg, Integer),
    Cmp(CmpOp, Reg, Reg, Reg),
    CmpImm(CmpOp, Reg, Reg, Integer),
    /// Jumps when the comparison result equals the flag.
    JumpCmp(CmpOp, Reg, Reg, bool, u32),
    JumpCmpImm(CmpOp, Reg, Integer, bool, u32),
    /// Calls the value in the register with the arguments in the registers after it.
    Call(Reg, u32),
    /// Calls a top-level function, leaving its result where the callee would be.
    CallFunction(Reg, u32),
    /// Prints the register after the result register.
    CallPrint(Reg),
    Ret(Reg),
}

impl Op {
    fn target(&mut self) -> Option<&mut u32> {
        match self {
            Op::Jump(t) | Op::JumpIf(.., t) | Op::JumpCmp(.., t) | Op::JumpCmpImm(.., t) => Some(t),
            _ => None,
        }
    }

    /// Lists the registers of the running frame that the instruction accesses.
    fn registers(self) -> impl Iterator<Item = Reg> {
        let registers = match self {
            Op::Int(d, _)
            | Op::Bool(d, _)
            | Op::Unit(d)
            | Op::Function(d, _)
            | Op::Builtin(d, _)
            | Op::Closure(d, _)
            | Op::Check(d)
            | Op::Clear(d)
            | Op::JumpIf(d, ..)
            | Op::JumpCmpImm(_, d, ..)
            | Op::Call(d, _)
            | Op::CallFunction(d, _)
            | Op::CallPrint(d)
            | Op::Ret(d) => [Some(d), None, None],
            Op::Field(d, s, _)
            | Op::Matches(d, s, _)
            | Op::StorePath(d, s, _)
            | Op::Make(d, s, ..)
            | Op::Move(d, s)
            | Op::Unary(_, d, s)
            | Op::ArithImm(_, d, s, _)
            | Op::CmpImm(_, d, s, _)
            | Op::JumpCmp(_, d, s, ..) => [Some(d), Some(s), None],
            Op::Arith(_, d, a, b) | Op::Cmp(_, d, a, b) => [Some(d), Some(a), Some(b)],
            Op::Fail(_) | Op::Jump(_) => [None; 3],
        };
        registers.into_iter().flatten()
    }
}

/// Locates an instruction, then its first and second operand expressions.
type Spans = [TextRange; 3];

struct Code {
    shapes: Vec<Rc<Shape>>,
    patterns: Vec<Pattern>,
    paths: Vec<Box<[usize]>>,
    ops: Vec<Op>,
    spans: Vec<Spans>,
    registers: u32,
    closure_regs: Vec<Reg>,
}

#[derive(Clone)]
struct Lambda {
    code: Rc<Code>,
    captures: Rc<[Reg]>,
}

struct Loop {
    first_reg: Reg,
    start: u32,
    result: Option<Reg>,
    breaks: Vec<usize>,
}

/// The right operand of a binary instruction.
enum Rhs {
    Reg(Reg),
    Imm(Integer),
}

/// A named register, flagged when it may hold an uninitialized local.
#[derive(Clone)]
struct Local {
    name: Rc<str>,
    reg: Reg,
    unset: bool,
}

/// Compiles one function or lambda body.
struct Body {
    shapes: Vec<Rc<Shape>>,
    patterns: Vec<Pattern>,
    paths: Vec<Box<[usize]>>,
    ops: Vec<Op>,
    spans: Vec<Spans>,
    scope: Vec<Local>,
    next: Reg,
    registers: Reg,
    closure_regs: BTreeSet<Reg>,
    loops: Vec<Loop>,
}

impl Body {
    fn new(scope: Vec<Local>, next: Reg) -> Self {
        Self {
            shapes: Vec::new(),
            patterns: Vec::new(),
            paths: Vec::new(),
            ops: Vec::new(),
            spans: Vec::new(),
            scope,
            next,
            registers: next,
            closure_regs: BTreeSet::new(),
            loops: Vec::new(),
        }
    }

    fn emit(&mut self, op: Op, spans: Spans) -> usize {
        self.ops.push(op);
        self.spans.push(spans);
        self.ops.len() - 1
    }

    fn here(&self) -> u32 {
        self.ops.len() as u32
    }

    fn patch(&mut self, at: usize) {
        let target = self.here();
        *self.ops[at].target().expect("patched a jump") = target;
    }

    fn temp(&mut self) -> Reg {
        let r = self.next;
        self.next += 1;
        self.registers = self.registers.max(self.next);
        r
    }

    fn bind(&mut self, name: &str, reg: Reg, unset: bool) {
        self.scope.push(Local {
            name: name.into(),
            reg,
            unset,
        });
    }

    fn resolve(&self, name: &str) -> Option<Local> {
        self.scope
            .iter()
            .rev()
            .find(|l| l.name.as_ref() == name)
            .cloned()
    }

    fn release_from(&mut self, first: Reg, span: TextRange) {
        for &r in self.closure_regs.range(first..self.next) {
            self.ops.push(Op::Unit(r));
            self.spans.push([span; 3]);
        }
    }

    fn finish(mut self) -> Code {
        // Thread jumps through unconditional jumps. Chains are shared (consecutive `break`s
        // jump to each other), so each resolved chain is remembered to keep this linear.
        let mut resolved = vec![None; self.ops.len()];
        for i in 0..self.ops.len() {
            let mut op = self.ops[i];
            if let Some(target) = op.target() {
                *target = final_target(&self.ops, *target, &mut resolved);
            }
            self.ops[i] = op;
        }
        // The interpreter relies on these facts to skip bounds checks.
        let len = self.ops.len();
        assert!(
            matches!(
                self.ops.last(),
                Some(Op::Ret(_) | Op::Jump(_) | Op::Fail(_))
            ),
            "code falls off its end"
        );
        for mut op in self.ops.iter().copied() {
            assert!(
                op.registers().all(|r| r < self.registers),
                "register out of frame"
            );
            assert!(
                op.target().is_none_or(|t| (*t as usize) < len),
                "jump out of code"
            );
        }
        Code {
            shapes: self.shapes,
            patterns: self.patterns,
            paths: self.paths,
            ops: self.ops,
            spans: self.spans,
            registers: self.registers,
            closure_regs: self.closure_regs.into_iter().collect(),
        }
    }
}

/// Follows unconditional jumps from `start`, recording the destination of every jump passed.
fn final_target(ops: &[Op], start: u32, resolved: &mut [Option<u32>]) -> u32 {
    let mut passed = Vec::new();
    let mut at = start;
    let end = loop {
        #[cfg(test)]
        probe::jump_followed();
        if let Some(end) = resolved[at as usize] {
            break end;
        }
        match ops[at as usize] {
            // A cycle of jumps loops forever wherever it is entered.
            Op::Jump(next) => {
                resolved[at as usize] = Some(at);
                passed.push(at);
                at = next;
            }
            _ => break at,
        }
    };
    for at in passed {
        resolved[at as usize] = Some(end);
    }
    end
}

// xxx: 현재 바이트코드 생성 중 문자열 이름을 해석하고 strip으로 Ann을 지운다. 두 작업을 앞 단계로 옮기는 일은 CFG 단계에서 다룬다.
fn strip(mut e: &Expr) -> &Expr {
    while let E::Ann(inner, _) = &e.kind {
        e = inner;
    }
    e
}

/// Reports whether evaluating the expression can never assign a local of this frame.
// xxx: store_free, pure, writes_last는 트리 모양으로 복사 생략을 판정하므로 뷰나 &mut가 생기면 틀린다. 별칭 분석은 CFG 단계에서 다룬다.
fn store_free(e: &Expr) -> bool {
    match &e.kind {
        E::Integer { .. }
        | E::Bool(_)
        | E::Unit
        | E::Var(_)
        | E::Break
        | E::Continue
        | E::Return(None) => true,
        // A lambda body assigns only its own frame.
        E::Lam { .. } => true,
        E::Make(_, args) => args.iter().all(|(_, a)| store_free(a)),
        E::Method(_, args, _) => args.iter().all(store_free),
        E::Field(x, _) => store_free(x),
        E::Match(x, arms) => {
            store_free(x)
                && arms
                    .iter()
                    .all(|Arm(_, g, b)| g.as_ref().is_none_or(store_free) && store_free(b))
        }
        E::App(f, args) => store_free(f) && args.iter().all(store_free),
        E::Block(stmts, tail) => {
            stmts.iter().all(|s| match s {
                Stmt::Destructure(_, _, e) | Stmt::Bind(_, _, e) | Stmt::Expr(e) => store_free(e),
                Stmt::Declare(..) => true,
                Stmt::Store(..) => false,
            }) && tail.as_deref().is_none_or(store_free)
        }
        E::If(c, y, n) => store_free(c) && store_free(y) && n.as_deref().is_none_or(store_free),
        E::Binary(_, x, y) => store_free(x) && store_free(y),
        E::Loop(x) | E::Return(Some(x)) | E::Ann(x, _) | E::Unary(_, x) => store_free(x),
    }
}

/// How a call reaches its callee.
enum Callee {
    Value,
    Function(u32),
    Print,
}

// xxx: HIR에서 바로 만든 바이트코드는 두 번째 제어 흐름 IR이다. CFG에서 바이트코드로 내리는 작업은 CFG 단계에서 다룬다.
struct Compiler<'a, 'vm> {
    types: &'a infer::Checked,
    lambdas: &'vm mut Rc<Vec<Lambda>>,
}

impl Compiler<'_, '_> {
    fn function(&mut self, f: &Function) -> Code {
        let scope = f.params.iter().enumerate().map(|(i, (n, _))| Local {
            name: n.as_str().into(),
            reg: i as Reg,
            unset: false,
        });
        let mut body = Body::new(scope.collect(), f.params.len() as Reg);
        for (i, (_, ty)) in f.params.iter().enumerate() {
            let scalar = match ty {
                Type::Unit => true,
                Type::Name(n, _) => !f.type_params.contains(n) && Type::is_primitive(n),
                _ => false,
            };
            if !scalar {
                body.closure_regs.insert(i as Reg);
            }
        }
        self.tail(&mut body, &f.body);
        body.finish()
    }

    fn may_hold_closure(ty: Option<&InferredType>) -> bool {
        !matches!(
            ty,
            Some(InferredType::Integer(_) | InferredType::Bool | InferredType::Unit)
        )
    }

    fn literal(&self, e: &Expr) -> Option<Integer> {
        let e = strip(e);
        match e.kind {
            E::Integer { .. } => self.types.literal(e.id),
            _ => None,
        }
    }

    fn local(&self, b: &Body, e: &Expr) -> Option<Local> {
        match &strip(e).kind {
            E::Var(n) => b.resolve(n),
            _ => None,
        }
    }

    fn callee(&self, b: &Body, e: &Expr) -> Callee {
        if let Some(target) = self
            .types
            .target(strip(e).id)
            .filter(|_| matches!(strip(e).kind, E::Var(_)))
        {
            return Callee::Function(target as u32);
        }
        match &strip(e).kind {
            E::Var(n) if n == "print" && b.resolve(n).is_none() => Callee::Print,
            _ => Callee::Value,
        }
    }

    /// Reports whether evaluation can neither fail, diverge nor write a local.
    fn pure(&self, b: &Body, e: &Expr) -> bool {
        match &strip(e).kind {
            E::Var(n) => {
                b.resolve(n).is_some()
                    || self.types.target(strip(e).id).is_some()
                    || Builtin::named(n).is_some()
            }
            E::Bool(_) | E::Unit => true,
            E::Integer { .. } => self.literal(e).is_some(),
            _ => false,
        }
    }

    /// Reports whether `to` writes the destination only after reading every operand.
    fn writes_last(e: &Expr) -> bool {
        matches!(
            strip(e).kind,
            E::Integer { .. }
                | E::Bool(_)
                | E::Unit
                | E::Var(_)
                | E::Unary(..)
                | E::Binary(BinOp::Arith(_) | BinOp::Cmp(_), ..)
        )
    }

    /// Returns a register holding the value, reading a local in place.
    fn any(&mut self, b: &mut Body, e: &Expr) -> Reg {
        if let Some(local) = self.local(b, e) {
            return local.reg;
        }
        let t = b.temp();
        self.to(b, e, t);
        t
    }

    fn operands(&mut self, b: &mut Body, x: &Expr, y: &Expr) -> (Reg, Rhs) {
        // A local read in place must not observe the right operand's effects or errors.
        let a = match self.local(b, x) {
            Some(l) if self.pure(b, y) || (!l.unset && store_free(y)) => l.reg,
            _ => {
                let t = b.temp();
                self.to(b, x, t);
                t
            }
        };
        let rhs = match self.literal(y) {
            Some(n) => Rhs::Imm(n),
            None => Rhs::Reg(self.any(b, y)),
        };
        (a, rhs)
    }

    fn lambda(
        &mut self,
        b: &Body,
        ty: Option<&InferredType>,
        params: &[(String, Option<Type>)],
        captures: &[String],
        body: &Expr,
    ) -> u32 {
        let outer: Vec<_> = captures
            .iter()
            .map(|n| b.resolve(n).expect("checked free local"))
            .collect();
        let arity = params.len() as Reg;
        // Parameters occupy the first registers and shadow captures of the same name.
        let scope = outer
            .iter()
            .enumerate()
            .map(|(i, l)| Local {
                reg: arity + i as Reg,
                ..l.clone()
            })
            .chain(params.iter().enumerate().map(|(i, (n, _))| Local {
                name: n.as_str().into(),
                reg: i as Reg,
                unset: false,
            }));
        let mut inner = Body::new(scope.collect(), arity + captures.len() as Reg);
        let mut ty = ty;
        while let Some(InferredType::All(_, body)) = ty {
            ty = Some(body);
        }
        for i in 0..arity {
            let param = match ty {
                Some(InferredType::Arr(args, _)) => args.get(i as usize),
                _ => None,
            };
            if Self::may_hold_closure(param) {
                inner.closure_regs.insert(i);
            }
        }
        for (i, local) in outer.iter().enumerate() {
            if b.closure_regs.contains(&local.reg) {
                inner.closure_regs.insert(arity + i as Reg);
            }
        }
        self.tail(&mut inner, body);
        Rc::make_mut(self.lambdas).push(Lambda {
            code: Rc::new(inner.finish()),
            captures: outer.iter().map(|l| l.reg).collect(),
        });
        self.lambdas.len() as u32 - 1
    }

    // xxx: tail, to, effect가 결과를 쓰는 위치에 따라 HIR 순회를 중복한다. 목적지를 명시해 합치는 일은 CFG 단계에서 다룬다.
    /// Evaluates the expression and returns its value from the frame.
    fn tail(&mut self, b: &mut Body, e: &Expr) {
        let mark = b.next;
        match &e.kind {
            E::Ann(x, _) => self.tail(b, x),
            E::Block(stmts, Some(t)) => {
                let scope = b.scope.len();
                for s in stmts {
                    self.stmt(b, s);
                }
                self.tail(b, t);
                b.scope.truncate(scope);
            }
            E::If(c, y, Some(n)) => {
                let skip = self.branch(b, c, false, e.span);
                self.tail(b, y);
                b.patch(skip);
                self.tail(b, n);
            }
            _ => {
                let r = self.any(b, e);
                b.emit(Op::Ret(r), [e.span; 3]);
            }
        }
        b.next = mark;
    }

    /// Evaluates into `dst`, which the expression itself cannot read.
    fn to(&mut self, b: &mut Body, e: &Expr, dst: Reg) {
        let mark = b.next;
        let span = e.span;
        let holds_closure = Self::may_hold_closure(self.types.type_at(e.id));
        if holds_closure {
            b.closure_regs.insert(dst);
        }
        match &e.kind {
            E::Make(shape, args) => {
                let start = b.next;
                for _ in args {
                    b.temp();
                }
                for (i, a) in args {
                    self.to(b, a, start + *i as Reg);
                }
                let layout = b.shapes.len() as u32;
                b.shapes.push(Rc::new(shape.clone()));
                b.emit(
                    Op::Make(
                        dst,
                        if args.is_empty() { dst } else { start },
                        args.len() as u32,
                        layout,
                    ),
                    [span; 3],
                );
            }
            E::Field(x, _) => {
                let r = self.any(b, x);
                b.emit(
                    Op::Field(dst, r, self.types.path(e.id)[0]),
                    [span, x.span, x.span],
                );
            }
            E::Method(_, args, _) => {
                let r = b.temp();
                for a in args {
                    let slot = b.temp();
                    self.to(b, a, slot);
                }
                b.emit(
                    Op::CallFunction(r, self.types.target(e.id).expect("checked method") as u32),
                    [span; 3],
                );
                b.emit(Op::Move(dst, r), [span; 3]);
            }
            E::Match(x, arms) => {
                let src = b.temp();
                self.to(b, x, src);
                let scope = b.scope.len();
                let first = b.next;
                let mut ends = Vec::new();
                for Arm(p, g, body) in arms {
                    let flag = b.temp();
                    let index = b.patterns.len() as u32;
                    b.patterns.push(p.clone());
                    b.emit(Op::Matches(flag, src, index), [span; 3]);
                    let miss = b.emit(Op::JumpIf(flag, false, 0), [span; 3]);
                    bind_pattern(b, p, src, span);
                    let guard = g.as_ref().map(|g| self.branch(b, g, false, g.span));
                    self.to(b, body, dst);
                    ends.push(b.emit(Op::Jump(0), [span; 3]));
                    if let Some(at) = guard {
                        b.patch(at);
                    }
                    b.patch(miss);
                    b.scope.truncate(scope);
                    b.next = first;
                }
                b.emit(Op::Fail(RuntimeKind::InvalidValue), [span; 3]);
                for end in ends {
                    b.patch(end);
                }
            }
            E::Integer { .. } => {
                let op = self
                    .literal(e)
                    .map_or(Op::Fail(RuntimeKind::InvalidValue), |n| Op::Int(dst, n));
                b.emit(op, [span; 3]);
            }
            E::Bool(v) => {
                b.emit(Op::Bool(dst, *v), [span; 3]);
            }
            E::Unit => {
                b.emit(Op::Unit(dst), [span; 3]);
            }
            E::Var(n) => {
                let op = if let Some(target) = self.types.target(e.id) {
                    Op::Function(dst, target as u32)
                } else if let Some(local) = b.resolve(n) {
                    Op::Move(dst, local.reg)
                } else if let Some(builtin) = Builtin::named(n) {
                    Op::Builtin(dst, builtin)
                } else {
                    Op::Fail(RuntimeKind::InvalidValue)
                };
                b.emit(op, [span; 3]);
            }
            E::Lam {
                params,
                captures,
                body,
            } => {
                let index = self.lambda(b, self.types.type_at(e.id), params, captures, body);
                b.emit(Op::Closure(dst, index), [span; 3]);
            }
            E::App(f, args) => {
                // Reuse the destination for the callee when the arguments can follow it.
                let callee = if dst + 1 == b.next { dst } else { b.temp() };
                if holds_closure {
                    b.closure_regs.insert(callee);
                }
                let kind = self.callee(b, f);
                if let Callee::Value = kind {
                    self.to(b, f, callee);
                }
                for a in args {
                    let t = b.temp();
                    self.to(b, a, t);
                }
                let op = match kind {
                    Callee::Value => Op::Call(callee, args.len() as u32),
                    Callee::Function(f) => Op::CallFunction(callee, f),
                    Callee::Print => Op::CallPrint(callee),
                };
                b.emit(op, [span; 3]);
                if callee != dst {
                    b.emit(Op::Move(dst, callee), [span; 3]);
                }
            }
            E::Ann(e, _) => self.to(b, e, dst),
            E::Block(stmts, tail) => {
                let scope = b.scope.len();
                for s in stmts {
                    self.stmt(b, s);
                }
                match tail {
                    Some(t) => self.to(b, t, dst),
                    None => {
                        b.emit(Op::Unit(dst), [span; 3]);
                    }
                }
                b.scope.truncate(scope);
            }
            E::If(c, y, n) => {
                let skip = self.branch(b, c, false, span);
                self.to(b, y, dst);
                let end = b.emit(Op::Jump(0), [span; 3]);
                b.patch(skip);
                match n {
                    Some(n) => self.to(b, n, dst),
                    None => {
                        b.emit(Op::Unit(dst), [span; 3]);
                    }
                }
                b.patch(end);
            }
            E::Loop(body) => self.repeat(b, body, Some(dst)),
            E::Break | E::Continue => self.control(b, e),
            E::Return(v) => self.ret(b, v.as_deref(), span),
            E::Unary(op, x) => {
                let src = self.any(b, x);
                b.emit(
                    Op::Unary(*op, dst, src),
                    [span, strip(x).span, strip(x).span],
                );
            }
            E::Binary(BinOp::Logic(op), x, y) => {
                self.to(b, x, dst);
                let at = b.emit(
                    Op::JumpIf(dst, *op == LogicOp::Or, 0),
                    [span, strip(x).span, strip(x).span],
                );
                self.to(b, y, dst);
                b.patch(at);
            }
            E::Binary(BinOp::Arith(op), x, y) => {
                let op = match self.operands(b, x, y) {
                    (a, Rhs::Imm(n)) => Op::ArithImm(*op, dst, a, n),
                    (a, Rhs::Reg(r)) => Op::Arith(*op, dst, a, r),
                };
                b.emit(op, [span, strip(x).span, strip(y).span]);
            }
            E::Binary(BinOp::Cmp(op), x, y) => {
                let op = match self.operands(b, x, y) {
                    (a, Rhs::Imm(n)) => Op::CmpImm(*op, dst, a, n),
                    (a, Rhs::Reg(r)) => Op::Cmp(*op, dst, a, r),
                };
                b.emit(op, [span, strip(x).span, strip(y).span]);
            }
        }
        b.release_from(mark, span);
        b.next = mark;
    }

    /// Evaluates only for effects and errors.
    fn effect(&mut self, b: &mut Body, e: &Expr) {
        let mark = b.next;
        let span = e.span;
        match &e.kind {
            E::Var(n) => match b.resolve(n) {
                Some(local) if local.unset => {
                    b.emit(Op::Check(local.reg), [span; 3]);
                }
                Some(_) => {}
                None if self.pure(b, e) => {}
                None => {
                    b.emit(Op::Fail(RuntimeKind::InvalidValue), [span; 3]);
                }
            },
            E::Integer { .. } | E::Bool(_) | E::Unit if self.pure(b, e) => {}
            // Creating a closure copies its captures without reading them.
            E::Lam { .. } => {}
            E::Ann(x, _) => self.effect(b, x),
            E::Block(stmts, tail) => {
                let scope = b.scope.len();
                for s in stmts {
                    self.stmt(b, s);
                }
                if let Some(t) = tail {
                    self.effect(b, t);
                }
                b.scope.truncate(scope);
            }
            E::If(c, y, n) => {
                let skip = self.branch(b, c, false, span);
                self.effect(b, y);
                if let Some(n) = n {
                    let end = b.emit(Op::Jump(0), [span; 3]);
                    b.patch(skip);
                    self.effect(b, n);
                    b.patch(end);
                } else {
                    b.patch(skip);
                }
            }
            E::Loop(body) => self.repeat(b, body, None),
            E::Break | E::Continue => self.control(b, e),
            E::Return(v) => self.ret(b, v.as_deref(), span),
            _ => {
                let t = b.temp();
                self.to(b, e, t);
            }
        }
        b.release_from(mark, span);
        b.next = mark;
    }

    fn repeat(&mut self, b: &mut Body, body: &Expr, result: Option<Reg>) {
        let start = b.here();
        b.loops.push(Loop {
            start,
            first_reg: b.next,
            result,
            breaks: Vec::new(),
        });
        self.effect(b, body);
        b.emit(Op::Jump(start), [body.span; 3]);
        for at in b.loops.pop().expect("open loop").breaks {
            b.patch(at);
        }
    }

    fn control(&mut self, b: &mut Body, e: &Expr) {
        let span = [e.span; 3];
        let Some(target) = b.loops.last() else {
            b.emit(Op::Fail(RuntimeKind::InvalidValue), span);
            return;
        };
        let (start, result) = (target.start, target.result);
        b.release_from(target.first_reg, e.span);
        if matches!(e.kind, E::Continue) {
            b.emit(Op::Jump(start), span);
            return;
        }
        if let Some(r) = result {
            b.emit(Op::Unit(r), span);
        }
        let at = b.emit(Op::Jump(0), span);
        b.loops.last_mut().expect("open loop").breaks.push(at);
    }

    fn ret(&mut self, b: &mut Body, value: Option<&Expr>, span: TextRange) {
        let (r, inner) = match value {
            Some(v) => (self.any(b, v), strip(v).span),
            None => {
                let t = b.temp();
                b.emit(Op::Unit(t), [span; 3]);
                (t, span)
            }
        };
        b.emit(Op::Ret(r), [span, inner, inner]);
    }

    /// Evaluates a condition and emits a jump taken when it equals `when`.
    fn branch(&mut self, b: &mut Body, c: &Expr, when: bool, span: TextRange) -> usize {
        let mark = b.next;
        let at = match &strip(c).kind {
            E::Binary(BinOp::Cmp(op), x, y) => {
                let op = match self.operands(b, x, y) {
                    (a, Rhs::Imm(n)) => Op::JumpCmpImm(*op, a, n, when, 0),
                    (a, Rhs::Reg(r)) => Op::JumpCmp(*op, a, r, when, 0),
                };
                b.emit(op, [strip(c).span, strip(x).span, strip(y).span])
            }
            _ => {
                let r = self.any(b, c);
                b.emit(Op::JumpIf(r, when, 0), [span, strip(c).span, strip(c).span])
            }
        };
        // A successful branch has only scalar operands left in its temporary registers.
        b.next = mark;
        at
    }

    fn stmt(&mut self, b: &mut Body, s: &Stmt) {
        match s {
            Stmt::Expr(e) => self.effect(b, e),
            Stmt::Bind(n, _, e) => {
                // The new local is out of scope in its own initializer.
                let r = b.temp();
                self.to(b, e, r);
                b.bind(n, r, false);
            }
            Stmt::Declare(n, _) => {
                let r = b.temp();
                b.emit(Op::Clear(r), [TextRange::default(); 3]);
                b.bind(n, r, true);
            }
            Stmt::Destructure(p, span, e) => {
                let r = b.temp();
                self.to(b, e, r);
                bind_pattern(b, p, r, *span);
            }
            Stmt::Store(
                Place::Var {
                    name,
                    span,
                    fields,
                    id,
                },
                e,
            ) => {
                let mark = b.next;
                match b.resolve(name) {
                    Some(local) if !fields.is_empty() => {
                        let r = b.temp();
                        self.to(b, e, r);
                        let path = b.paths.len() as u32;
                        b.paths.push(self.types.path(*id).into());
                        b.emit(Op::StorePath(local.reg, r, path), [*span; 3]);
                    }
                    Some(local) if Self::writes_last(e) => self.to(b, e, local.reg),
                    Some(local) => {
                        let t = b.temp();
                        self.to(b, e, t);
                        if Self::may_hold_closure(self.types.type_at(e.id)) {
                            b.closure_regs.insert(local.reg);
                        }
                        b.emit(Op::Move(local.reg, t), [*span; 3]);
                    }
                    None => {
                        let t = b.temp();
                        self.to(b, e, t);
                        b.emit(Op::Fail(RuntimeKind::InvalidValue), [*span; 3]);
                    }
                }
                b.release_from(mark, *span);
                b.next = mark;
            }
        }
    }
}

fn bind_pattern(b: &mut Body, p: &Pattern, src: Reg, span: TextRange) {
    match p {
        Pattern::Any(Some(n)) => b.bind(n, src, false),
        Pattern::Product(_, ps) => {
            for (i, p) in ps.iter().enumerate() {
                let r = b.temp();
                b.emit(Op::Field(r, src, i), [span; 3]);
                b.closure_regs.insert(r);
                bind_pattern(b, p, r, span);
            }
        }
        _ => {}
    }
}

fn matches_pattern(value: &Value, p: &Pattern) -> bool {
    match (p, value) {
        (Pattern::Any(_), _) | (Pattern::Unit, Value::Unit) => true,
        (Pattern::Integer(n, _), Value::Integer(v)) => *n == v.value(),
        (Pattern::Bool(b), Value::Bool(v)) => b == v,
        (Pattern::Product(s, ps), Value::Product(v)) => {
            s == v.shape.as_ref() && ps.iter().zip(&v.fields).all(|(p, v)| matches_pattern(v, p))
        }
        _ => false,
    }
}

#[derive(Clone, Default)]
pub(crate) struct Vm {
    functions: Rc<Vec<Rc<Code>>>,
    lambdas: Rc<Vec<Lambda>>,
    scope: Vec<Local>,
    // Saved registers that may hold closures, for capture tracking in later chunks.
    closure_regs: BTreeSet<Reg>,
    stack: Vec<Value>,
}

struct Frame<'a> {
    code: &'a Code,
    pc: usize,
    base: usize,
}

/// Runs main and writes its output to the supplied writer.
pub fn eval(program: &Program, out: &mut dyn Write) -> Result<(), Diagnostic> {
    let functions = &program.module.functions;
    let Some((entry, main)) = functions.iter().enumerate().find(|(_, f)| f.name == "main") else {
        return Err(Diagnostic::new(
            DiagnosticKind::Entry(EntryKind::MissingMain),
            None,
            "missing main function",
        ));
    };
    if !main.params.is_empty() {
        return Err(Diagnostic::new(
            DiagnosticKind::Entry(EntryKind::InvalidMain),
            main.name_span,
            "main must have no parameters",
        ));
    }

    let mut vm = Vm::default();
    vm.compile(functions, &program.types);
    let value = vm.functions[entry].run(&vm.functions, &vm.lambdas, &mut vm.stack, out)?;
    if !matches!(main.result, Some(Type::Unit)) {
        writeln!(out, "{value}").map_err(|_| runtime(RuntimeKind::Output, main.body.span))?;
    }
    Ok(())
}

impl Vm {
    pub(crate) fn compile(&mut self, functions: &[Function], types: &infer::Checked) {
        if functions.is_empty() {
            return;
        }
        let mut compiler = Compiler {
            types,
            lambdas: &mut self.lambdas,
        };
        Rc::make_mut(&mut self.functions)
            .extend(functions.iter().map(|f| Rc::new(compiler.function(f))));
    }

    pub(crate) fn statements(
        &mut self,
        block: &Expr,
        types: &infer::Checked,
        out: &mut dyn Write,
    ) -> Result<bool, Diagnostic> {
        // The chunk only pushes onto the saved scope, so truncation restores it.
        let scope = self.scope.len();
        let stack = self.stack.clone();
        let lambdas = self.lambdas.len();
        self.run_statements(block, types, out).inspect_err(|_| {
            self.scope.truncate(scope);
            self.stack = stack;
            if self.lambdas.len() > lambdas {
                Rc::make_mut(&mut self.lambdas).truncate(lambdas);
            }
        })
    }

    fn run_statements(
        &mut self,
        block: &Expr,
        types: &infer::Checked,
        out: &mut dyn Write,
    ) -> Result<bool, Diagnostic> {
        let E::Block(stmts, tail) = &block.kind else {
            unreachable!("lowered REPL block")
        };
        let mut compiler = Compiler {
            types,
            lambdas: &mut self.lambdas,
        };
        let mut body = Body::new(std::mem::take(&mut self.scope), self.stack.len() as Reg);
        body.closure_regs = self.closure_regs.clone();
        for stmt in stmts {
            compiler.stmt(&mut body, stmt);
        }
        // Return through a temporary so Ret cannot consume a persistent local.
        let result = body.temp();
        if let Some(tail) = tail {
            compiler.to(&mut body, tail, result);
        } else {
            body.emit(Op::Unit(result), [block.span; 3]);
        }
        body.emit(Op::Ret(result), [block.span; 3]);
        self.scope = std::mem::take(&mut body.scope);
        // The entry frame never clears its closure registers, so its code needs no list.
        let mut closure_regs = std::mem::take(&mut body.closure_regs);
        closure_regs.split_off(&result);
        let value = body
            .finish()
            .run(&self.functions, &self.lambdas, &mut self.stack, out)?;
        self.stack.truncate(result as usize);
        let echo = !matches!(value, Value::Unit);
        if echo {
            writeln!(out, "{value}").map_err(|_| runtime(RuntimeKind::Output, block.span))?;
        }
        self.closure_regs = closure_regs;
        self.release_unreachable();
        Ok(echo)
    }

    /// Drops values no name can reach, such as shadowed bindings and destructured temporaries.
    /// Closures keep their own copies of captured values.
    fn release_unreachable(&mut self) {
        let mut names = std::collections::HashSet::new();
        let visible: Vec<_> = self
            .scope
            .iter()
            .rev()
            .map(|local| names.insert(&*local.name))
            .collect();
        let mut visible = visible.into_iter().rev();
        self.scope.retain(|_| visible.next().unwrap());
        let mut live = vec![false; self.stack.len()];
        for local in &self.scope {
            live[local.reg as usize] = true;
        }
        self.closure_regs.retain(|&r| live[r as usize]);
        for (value, live) in self.stack.iter_mut().zip(live) {
            if !live {
                *value = Value::Unit;
            }
        }
    }
}

impl Code {
    fn run(
        &self,
        functions: &[Rc<Code>],
        lambdas: &[Lambda],
        stack: &mut Vec<Value>,
        out: &mut dyn Write,
    ) -> Result<Value, Diagnostic> {
        let mut frames = Vec::new();
        let mut code = self;
        let mut ops = code.ops.as_slice();
        let mut pc = 0;
        let mut base = 0;
        // Grow the entry frame around the saved locals before borrowing its registers.
        stack.resize(code.registers as usize, Value::Unit);
        // The running frame's registers, re-sliced whenever the frame or the stack changes.
        let mut regs = &mut stack[..];

        macro_rules! fail {
            ($kind:expr, $which:expr) => {
                return Err(runtime($kind, code.spans[pc - 1][$which]))
            };
        }
        // SAFETY (for `get`, `set` and the instruction fetch): the checks at the end of
        // `Body::finish` prove every register operand is below `code.registers`, every jump lands
        // inside `code.ops` and the last instruction cannot fall through. `regs` always holds at
        // least `code.registers` values: entry and `enter!` resize before slicing, and returns
        // never shrink the stack.
        macro_rules! get {
            ($r:expr) => {
                unsafe { regs.get_unchecked($r as usize) }
            };
        }
        macro_rules! set {
            ($r:expr, $value:expr) => {{
                let value = $value;
                *unsafe { regs.get_unchecked_mut($r as usize) } = value;
            }};
        }
        macro_rules! read {
            ($r:expr, $which:expr) => {{
                let value = get!($r);
                if let Value::Uninit = value {
                    fail!(RuntimeKind::Uninitialized, $which);
                }
                value
            }};
        }
        // xxx: 연산마다 실행 중 정수 타입을 판별한다. 타입이 정해진 연산으로 내리는 일은 CFG 단계에서 다룬다.
        macro_rules! int {
            ($r:expr, $which:expr) => {
                match get!($r) {
                    Value::Integer(n) => *n,
                    Value::Uninit => fail!(RuntimeKind::Uninitialized, $which),
                    _ => fail!(RuntimeKind::InvalidValue, 0),
                }
            };
        }
        macro_rules! arith {
            ($op:expr, $a:expr, $b:expr) => {
                match arithmetic::binary($op, $a, $b) {
                    Ok(n) => Value::Integer(n),
                    Err(kind) => fail!(kind, 0),
                }
            };
        }
        // Enters the callee with its slot at the given absolute index.
        macro_rules! enter {
            ($code:expr, $slot:expr) => {{
                let slot = $slot;
                if frames.len() + 1 >= MAX_CALL_DEPTH {
                    fail!(RuntimeKind::StackOverflow, 0);
                }
                frames.push(Frame { code, pc, base });
                code = $code;
                ops = code.ops.as_slice();
                pc = 0;
                base = slot + 1;
                let end = base + code.registers as usize;
                if stack.len() < end {
                    stack.resize(end, Value::Unit);
                }
            }};
        }

        loop {
            let op = *unsafe { ops.get_unchecked(pc) };
            pc += 1;
            match op {
                Op::Make(d, start, count, i) => {
                    let values = regs[start as usize..start as usize + count as usize].to_vec();
                    set!(
                        d,
                        Value::Product(Rc::new(Product {
                            shape: code.shapes[i as usize].clone(),
                            fields: values
                        }))
                    );
                }
                Op::Field(d, r, i) => {
                    let Value::Product(p) = read!(r, 1) else {
                        fail!(RuntimeKind::InvalidValue, 0)
                    };
                    set!(d, p.fields[i].clone());
                }
                Op::Matches(d, r, i) => set!(
                    d,
                    Value::Bool(matches_pattern(read!(r, 1), &code.patterns[i as usize]))
                ),
                Op::StorePath(r, s, path) => {
                    let value = read!(s, 1).clone();
                    let mut slot = &mut regs[r as usize];
                    for &i in &code.paths[path as usize] {
                        if matches!(slot, Value::Uninit) {
                            fail!(RuntimeKind::Uninitialized, 0);
                        }
                        let Value::Product(p) = slot else {
                            fail!(RuntimeKind::InvalidValue, 0)
                        };
                        slot = &mut Rc::make_mut(p).fields[i];
                    }
                    *slot = value;
                }
                Op::Int(d, n) => set!(d, Value::Integer(n)),
                Op::Bool(d, v) => set!(d, Value::Bool(v)),
                Op::Unit(d) => set!(d, Value::Unit),
                Op::Function(d, f) => set!(d, Value::Function(f)),
                Op::Builtin(d, b) => set!(d, Value::Builtin(b)),
                Op::Fail(kind) => fail!(kind, 0),
                Op::Move(d, s) => {
                    let value = read!(s, 1).clone();
                    set!(d, value);
                }
                Op::Check(r) => {
                    read!(r, 1);
                }
                Op::Clear(r) => set!(r, Value::Uninit),
                Op::Jump(target) => pc = target as usize,
                Op::JumpIf(r, when, target) => match read!(r, 1) {
                    Value::Bool(v) => {
                        if *v == when {
                            pc = target as usize;
                        }
                    }
                    _ => fail!(RuntimeKind::InvalidValue, 0),
                },
                Op::Unary(op, d, s) => {
                    let value = match (op, read!(s, 1)) {
                        (UnOp::Not, Value::Bool(v)) => Value::Bool(!v),
                        (UnOp::Neg, Value::Integer(n)) => match arithmetic::negate(*n) {
                            Ok(n) => Value::Integer(n),
                            Err(kind) => fail!(kind, 0),
                        },
                        _ => fail!(RuntimeKind::InvalidValue, 0),
                    };
                    set!(d, value);
                }
                Op::Arith(op, d, a, b) => {
                    let (a, b) = (int!(a, 1), int!(b, 2));
                    set!(d, arith!(op, a, b));
                }
                Op::ArithImm(op, d, a, b) => {
                    let a = int!(a, 1);
                    set!(d, arith!(op, a, b));
                }
                Op::Cmp(op, d, a, b) => {
                    let Some(order) = order(read!(a, 1), read!(b, 2)) else {
                        fail!(RuntimeKind::InvalidValue, 0);
                    };
                    set!(d, Value::Bool(op.compare(order)));
                }
                Op::CmpImm(op, d, a, b) => {
                    let a = int!(a, 1);
                    set!(d, Value::Bool(op.compare(a.cmp(&b))));
                }
                Op::JumpCmp(op, a, b, when, target) => {
                    let Some(order) = order(read!(a, 1), read!(b, 2)) else {
                        fail!(RuntimeKind::InvalidValue, 0);
                    };
                    if op.compare(order) == when {
                        pc = target as usize;
                    }
                }
                Op::JumpCmpImm(op, a, b, when, target) => {
                    let a = int!(a, 1);
                    if op.compare(a.cmp(&b)) == when {
                        pc = target as usize;
                    }
                }
                Op::Closure(d, index) => {
                    let lambda = &lambdas[index as usize];
                    let captures = lambda.captures.iter().map(|&r| regs[r as usize].clone());
                    let closure = Closure::new(index, captures);
                    set!(d, Value::Closure(Rc::new(closure)));
                }
                Op::CallPrint(r) => {
                    let r = r as usize;
                    writeln!(out, "{}", regs[r + 1])
                        .map_err(|_| runtime(RuntimeKind::Output, code.spans[pc - 1][0]))?;
                    regs[r] = Value::Unit;
                }
                Op::CallFunction(r, f) => {
                    set!(r, Value::Unit);
                    enter!(&*functions[f as usize], base + r as usize);
                    regs = &mut stack[base..];
                }
                Op::Call(r, argc) => {
                    let (callee, captured) = match &regs[r as usize] {
                        Value::Builtin(Builtin::Box) => {
                            let value = regs[r as usize + 1].clone();
                            set!(
                                r,
                                Value::Product(Rc::new(Product {
                                    shape: Rc::new(Shape::Box),
                                    fields: vec![value]
                                }))
                            );
                            continue;
                        }
                        Value::Builtin(Builtin::Unbox) => {
                            let Value::Product(p) = &regs[r as usize + 1] else {
                                fail!(RuntimeKind::InvalidValue, 0)
                            };
                            set!(r, p.fields[0].clone());
                            continue;
                        }
                        Value::Builtin(Builtin::Print) => {
                            let r = r as usize;
                            writeln!(out, "{}", regs[r + 1])
                                .map_err(|_| runtime(RuntimeKind::Output, code.spans[pc - 1][0]))?;
                            regs[r] = Value::Unit;
                            continue;
                        }
                        Value::Function(f) => (&*functions[*f as usize], 0),
                        Value::Closure(c) => (&*lambdas[c.code as usize].code, c.len),
                        _ => fail!(RuntimeKind::InvalidValue, 0),
                    };
                    let slot = base + r as usize;
                    enter!(callee, slot);
                    // A closure stays in the callee slot, so copy its captures from there.
                    let at = base + argc as usize;
                    for i in 0..captured {
                        let Value::Closure(closure) = &stack[slot] else {
                            unreachable!("callee slot changed")
                        };
                        let value = closure.capture(i).clone();
                        stack[at + i] = value;
                    }
                    stack[slot] = Value::Unit;
                    regs = &mut stack[base..];
                }
                Op::Ret(r) => {
                    read!(r, 1);
                    let value = std::mem::replace(
                        unsafe { regs.get_unchecked_mut(r as usize) },
                        Value::Unit,
                    );
                    let Some(caller) = frames.pop() else {
                        return Ok(value);
                    };
                    // Drop closures left in the callee's registers without shrinking `stack`, so the
                    // next call reuses the capacity without resizing.
                    for &r in &code.closure_regs {
                        regs[r as usize] = Value::Unit;
                    }
                    stack[base - 1] = value;
                    code = caller.code;
                    ops = code.ops.as_slice();
                    pc = caller.pc;
                    base = caller.base;
                    regs = &mut stack[base..];
                }
            }
        }
    }
}

/// Counters that let tests observe resource use the guest language cannot express.
#[cfg(test)]
mod probe {
    use std::cell::Cell;

    thread_local! {
        static CREATED: Cell<usize> = const { Cell::new(0) };
        static LIVE: Cell<usize> = const { Cell::new(0) };
        static PEAK: Cell<usize> = const { Cell::new(0) };
        static JUMPS: Cell<usize> = const { Cell::new(0) };
    }

    pub(super) fn closure_created() {
        CREATED.set(CREATED.get() + 1);
        let live = LIVE.get() + 1;
        LIVE.set(live);
        PEAK.set(PEAK.get().max(live));
    }

    pub(super) fn creations() -> usize {
        CREATED.get()
    }

    pub(super) fn closure_dropped() {
        LIVE.set(LIVE.get() - 1);
    }

    pub(super) fn jump_followed() {
        JUMPS.set(JUMPS.get() + 1);
    }

    /// Returns the peak number of live closures and the jumps followed, then resets both.
    pub(super) fn take() -> (usize, usize) {
        (PEAK.replace(LIVE.get()), JUMPS.replace(0))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn compiled(src: &str) -> Vm {
        let program = crate::check(src).unwrap_or_else(|e| panic!("{e:?}"));
        probe::take();
        let mut vm = Vm::default();
        vm.compile(&program.module.functions, &program.types);
        vm
    }

    #[test]
    fn appending_functions_preserves_lambda_targets() {
        let program = crate::check(
            "fn first() -> i32 { f = () -> 17i32; f() }
             fn second() -> i32 { g = () -> 25i32; first() + g() }",
        )
        .unwrap();
        let (first, second) = program.module.functions.split_at(1);
        let mut vm = Vm::default();
        vm.compile(first, &program.types);
        assert_eq!(
            vm.functions[0]
                .run(&vm.functions, &vm.lambdas, &mut vec![], &mut Vec::new())
                .unwrap()
                .to_string(),
            "17"
        );
        vm.compile(second, &program.types);
        assert_eq!(
            vm.functions[1]
                .run(&vm.functions, &vm.lambdas, &mut vec![], &mut Vec::new())
                .unwrap()
                .to_string(),
            "42"
        );
    }

    #[test]
    fn repl_releases_values_no_name_can_reach() {
        let parse = |s| syntax::parse_submission(s).into_result().unwrap();
        let mut session = crate::ReplSession::default();
        for input in [
            "_ = () -> 1u8",
            "x = () -> 1u8",
            "x = 2u8",
            "(a, b) = (() -> 3u8, 4u8)",
        ] {
            session.submit(parse(input), &mut Vec::new()).unwrap();
        }
        let closures = session.vm.stack.iter();
        assert_eq!(
            closures.filter(|v| matches!(v, Value::Closure(_))).count(),
            1
        );
        assert_eq!(session.vm.scope.len(), 3);
    }

    #[test]
    fn repl_keeps_closure_registers_when_the_echo_fails() {
        struct Broken;

        impl Write for Broken {
            fn write(&mut self, _: &[u8]) -> std::io::Result<usize> {
                Err(std::io::ErrorKind::BrokenPipe.into())
            }

            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }

        let parse = |s| syntax::parse_submission(s).into_result().unwrap();
        let mut session = crate::ReplSession::default();
        session
            .submit(parse("mut x = 1u8"), &mut Vec::new())
            .unwrap();
        assert!(session
            .submit(parse("f = () -> x; 9u8"), &mut Broken)
            .is_err());
        assert!(session.vm.closure_regs.is_empty());
    }

    #[test]
    fn repl_reuses_the_previous_closure() {
        let parse = |s| syntax::parse_submission(s).into_result().unwrap();
        let mut out = Vec::new();
        let mut session = crate::ReplSession::default();
        session
            .submit(parse("mut x = 1u8; f = () -> x; x"), &mut out)
            .unwrap();
        let creations = probe::creations();
        session.submit(parse("x := x + 1; x"), &mut out).unwrap();
        assert_eq!(probe::creations(), creations);
        assert!(session
            .submit(parse("x := 9; print(x); 255u8 + 1"), &mut out)
            .is_err());
        session
            .submit(parse("old = x; x = 7u8; old + f()"), &mut out)
            .unwrap();
        assert_eq!(out, b"1\n2\n9\n3\n");
    }

    #[test]
    fn returning_releases_the_callee_registers() {
        // While the recursion unwinds, every level builds a 200-link closure chain in its own
        // registers and drops it on return, so about one chain should be alive at a time.
        let src = "fn down(n: i32) -> i32 {
                if n == 0i32 { 0i32 } else {
                    // Locals before the call place each callee frame above its caller's.
                    a = n; b = n; c = n; d = n; e = n; f = n; g = n; h = n
                    r = down(n - 1i32)
                    mut f = () -> n
                    mut i = 0i32
                    while i < 200i32 {
                        g = f
                        f := () -> g() +% 1i32
                        i := i + 1i32
                    }
                    r +% f()
                }
            }
            fn main() -> i32 { down(40) }";
        let program = crate::check(src).unwrap();
        probe::take();
        let mut out = Vec::new();
        eval(&program, &mut out).unwrap();
        assert_eq!(out, b"8820\n");
        let (peak, _) = probe::take();
        assert!(peak < 2 * 201, "{peak} closures were alive at once");
    }

    #[test]
    fn leaving_blocks_releases_closures() {
        for exit in ["", "break", "continue"] {
            let block = "mut chain = () -> n; mut i = 0i32;
                while i < 32i32 { prev = chain; chain := () -> prev(); i := i + 1i32 }";
            let before_call = match exit {
                "" => format!("{{ {block} }}"),
                "break" => format!("loop {{ {block}; break }}"),
                _ => format!("mut first = true; loop {{ if !first {{ break }}; first := false; {block}; continue }}"),
            };
            let src = format!(
                "fn down(n: i32) {{ {before_call}; if n > 0i32 {{ down(n - 1i32) }} }}
                fn main() {{ down(8i32) }}"
            );
            let program = crate::check(&src).unwrap();
            probe::take();
            eval(&program, &mut Vec::new()).unwrap();
            let (peak, _) = probe::take();
            assert_eq!(peak, 33, "block exit {exit:?}");
        }
    }

    #[test]
    fn jump_threading_is_linear() {
        // Each `break` jumps to the next loop's `break`, forming one long shared chain.
        let src = format!(
            "fn main() {{\n{}{} }}",
            "loop { break }\n".repeat(2000),
            "loop { loop { break }; continue }\n".repeat(256)
        );
        let vm = compiled(&src);
        let ops: usize = vm.functions.iter().map(|c| c.ops.len()).sum();
        let (_, jumps) = probe::take();
        assert!(
            jumps <= 4 * ops,
            "followed {jumps} jumps for {ops} instructions"
        );
    }
}
