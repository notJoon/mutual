//! Compiles checked functions to register bytecode, then runs it with an explicit call stack.
//!
//! Every local lives in a fixed register of its frame, so reads need no name lookup. Frames
//! share one value stack: a callee's registers start right after its callee slot, where the
//! caller placed the arguments, and the result replaces the callee slot.
use crate::cfg::{self, Action, Exit, Graph, Input, Operand, Rhs};
use crate::{arithmetic, Diagnostic, DiagnosticKind, EntryKind, Program};
use infer::{
    hir::{ArithOp, BinOp, Builtin, CmpOp, Expr, Function, Pattern, Shape, Type, UnOp},
    integer::Integer,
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
    /// Guest calls exceed [`MAX_CALL_DEPTH`].
    StackOverflow,
    /// A register marked uninitialized after declaration or move was read (defense-in-depth trap
    /// behind static [`DiagnosticKind::Ownership`] checks).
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
    // xxx: 현재 Uninit, Check, Clear로 실행 중 초기화를 검사한다. 정적 초기화 분석은 3단계에서 다룬다.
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

#[derive(Default)]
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

// A visible name in the saved REPL frame.
#[derive(Clone)]
struct Local {
    type_id: infer::hir::ExprId,
    name: Rc<str>,
    reg: Reg,
    unset: bool,
}

struct Compiler<'a> {
    code: Code,
    lambdas: &'a mut Rc<Vec<Lambda>>,
    scratch: Reg,
    release: Vec<Reg>,
}

impl Compiler<'_> {
    fn emit(&mut self, op: Op, spans: Spans) {
        self.code.ops.push(op);
        self.code.spans.push(spans);
    }

    fn slot(&mut self) -> Reg {
        let r = self.scratch;
        self.scratch += 1;
        self.code.registers = self.code.registers.max(self.scratch);
        r
    }

    fn put(&mut self, dst: Reg, operand: &Operand, span: TextRange) {
        let Operand(input, source) = operand;
        let op = match input {
            Input::Read(p) | Input::Move(p) => {
                let mut from = p.0;
                for &field in &p.1 {
                    self.emit(Op::Field(dst, from, field), [span, *source, *source]);
                    from = dst;
                }
                if p.1.is_empty() {
                    self.emit(Op::Move(dst, from), [span, *source, *source]);
                    if matches!(input, Input::Move(_)) && dst != from {
                        self.emit(Op::Clear(from), [span; 3]);
                    }
                }
                return;
            }
            Input::Int(n) => Op::Int(dst, *n),
            Input::Unit => Op::Unit(dst),
            Input::Bool(v) => Op::Bool(dst, *v),
            Input::Function(f) => Op::Function(dst, *f),
            Input::Builtin(b) => Op::Builtin(dst, *b),
        };
        self.emit(op, [span, *source, *source]);
    }

    fn stage(&mut self, v: &Operand, g: &Graph) -> Reg {
        let r = self.slot();
        self.put(r, v, v.1);
        if matches!(&v.0, Input::Read(p) | Input::Move(p) if g.locals[p.0 as usize].closure) {
            self.release.push(r);
        }
        r
    }

    fn read(&mut self, v: &Operand, g: &Graph) -> Reg {
        match &v.0 {
            Input::Read(p) if p.1.is_empty() => p.0,
            _ => self.stage(v, g),
        }
    }

    fn window(&mut self, args: &[Operand], g: &Graph) {
        for arg in args {
            self.stage(arg, g);
        }
    }

    fn assign(&mut self, dst: Reg, rhs: &Rhs, span: TextRange, g: &Graph) {
        let (op, spans) = match rhs {
            Rhs::Use(v) => return self.put(dst, v, span),
            Rhs::Uninit => (Op::Clear(dst), [span; 3]),
            Rhs::Unary(op, v) => (Op::Unary(*op, dst, self.read(v, g)), [span, v.1, v.1]),
            Rhs::Binary(op, a, b) => {
                let left = self.read(a, g);
                let op = match (op, &b.0) {
                    (BinOp::Arith(op), Input::Int(n)) => Op::ArithImm(*op, dst, left, *n),
                    (BinOp::Cmp(op), Input::Int(n)) => Op::CmpImm(*op, dst, left, *n),
                    (BinOp::Arith(op), _) => Op::Arith(*op, dst, left, self.read(b, g)),
                    (BinOp::Cmp(op), _) => Op::Cmp(*op, dst, left, self.read(b, g)),
                    _ => unreachable!(),
                };
                (op, [span, a.1, b.1])
            }
            Rhs::Matches(v, p) => {
                let r = self.read(v, g);
                let index = self.code.patterns.len() as u32;
                self.code.patterns.push(p.clone());
                (Op::Matches(dst, r, index), [span, v.1, v.1])
            }
            Rhs::Closure(graph, captures) => {
                let code = generate(graph, self.lambdas);
                let id = self.lambdas.len() as u32;
                Rc::make_mut(self.lambdas).push(Lambda {
                    code: Rc::new(code),
                    captures: captures.as_slice().into(),
                });
                (Op::Closure(dst, id), [span; 3])
            }
            Rhs::Make(shape, args) => {
                let start = self.scratch;
                self.window(args, g);
                let id = self.code.shapes.len() as u32;
                self.code.shapes.push(Rc::new(shape.clone()));
                let base = if args.is_empty() { dst } else { start };
                (Op::Make(dst, base, args.len() as u32, id), [span; 3])
            }
            Rhs::Call(callee, args) => {
                let slot = self.slot();
                let call = match callee.0 {
                    Input::Function(f) => Op::CallFunction(slot, f),
                    Input::Builtin(Builtin::Print) => Op::CallPrint(slot),
                    _ => {
                        self.put(slot, callee, callee.1);
                        Op::Call(slot, args.len() as u32)
                    }
                };
                self.window(args, g);
                self.emit(call, [span; 3]);
                if g.locals[dst as usize].closure {
                    self.release.push(slot);
                }
                (Op::Move(dst, slot), [span; 3])
            }
        };
        self.emit(op, spans);
    }

    fn clear(&mut self, span: TextRange) {
        while let Some(r) = self.release.pop() {
            self.emit(Op::Unit(r), [span; 3]);
        }
    }

    fn block(&mut self, g: &Graph, i: usize) {
        let start = self.code.ops.len();
        let b = &g.blocks[i];
        let base = g.locals.len() as Reg;
        for (index, (step, span)) in b.steps.iter().enumerate() {
            self.scratch = base;
            match step {
                #[cfg(debug_assertions)]
                Action::Live(_) | Action::Scope(_) => {}
                Action::GuardViolation | Action::CheckDrop(_) => {}
                Action::Drop(id) => {
                    if g.locals[*id as usize].closure {
                        self.emit(Op::Unit(*id), [*span; 3]);
                    }
                }
                Action::Assign(p, rhs) if p.1.is_empty() => {
                    if let (Rhs::Use(v), Some((Action::Drop(dead), _))) =
                        (rhs, b.steps.get(index + 1))
                    {
                        match &v.0 {
                            Input::Read(s) if s.1.is_empty() && *dead == p.0 => {
                                if g.locals[s.0 as usize].unset {
                                    self.emit(Op::Check(s.0), [v.1; 3]);
                                }
                                continue;
                            }
                            // Send the preceding scalar result straight to its final destination.
                            Input::Read(s) if s.1.is_empty() && s.0 == *dead => {
                                if let Some(
                                    Op::Arith(_, d, ..)
                                    | Op::ArithImm(_, d, ..)
                                    | Op::Cmp(_, d, ..)
                                    | Op::CmpImm(_, d, ..)
                                    | Op::Unary(_, d, _),
                                ) = self.code.ops[start..].last_mut()
                                {
                                    if *d == *dead {
                                        *d = p.0;
                                        continue;
                                    }
                                }
                            }
                            Input::Read(_) | Input::Move(_) => {}
                            _ if *dead == p.0 => continue,
                            _ => {}
                        }
                    }
                    self.assign(p.0, rhs, *span, g);
                }
                Action::Assign(p, Rhs::Use(v)) => {
                    let src = self.read(v, g);
                    let index = self.code.paths.len() as u32;
                    self.code.paths.push(p.1.as_slice().into());
                    self.emit(Op::StorePath(p.0, src, index), [*span, v.1, v.1]);
                }
                Action::Assign(..) => unreachable!("projected assignment takes an operand"),
            }
            self.clear(*span);
        }
        self.scratch = base;
        let (exit, span) = b.exit.as_ref().expect("terminated block");
        match exit {
            Exit::Goto(to) if *to == i + 1 => {}
            Exit::Goto(to) => self.emit(Op::Jump(*to as u32), [*span; 3]),
            Exit::Fail(kind) => self.emit(Op::Fail(*kind), [*span; 3]),
            Exit::Return(v) => {
                let r = self.read(v, g);
                self.emit(Op::Ret(r), [*span, v.1, v.1]);
            }
            Exit::If(v, y, n) => {
                let r = self.read(v, g);
                // A successful branch reads a Boolean, even through a pattern projection.
                self.release.clear();
                let (when, target, other) = if *n == i + 1 {
                    (true, *y, *n)
                } else {
                    (false, *n, *y)
                };
                let target = target as u32;
                let killed = |to: usize| matches!(g.blocks[to].steps.first(), Some((Action::Drop(id), _)) if *id == r);
                let last = (self.code.ops.len() > start && killed(*y) && killed(*n))
                    .then(|| self.code.ops.last_mut().map(|op| (*op, op)))
                    .flatten();
                match last {
                    Some((Op::CmpImm(c, d, a, b), op)) if d == r => {
                        *op = Op::JumpCmpImm(c, a, b, when, target)
                    }
                    Some((Op::Cmp(c, d, a, b), op)) if d == r => {
                        *op = Op::JumpCmp(c, a, b, when, target)
                    }
                    _ => self.emit(Op::JumpIf(r, when, target), [*span, v.1, v.1]),
                }
                if other != i + 1 {
                    self.emit(Op::Jump(other as u32), [*span; 3]);
                }
            }
        }
    }
}

fn generate(g: &Graph, lambdas: &mut Rc<Vec<Lambda>>) -> Code {
    let mut c = Compiler {
        code: Code {
            registers: g.locals.len() as Reg,
            closure_regs: g
                .locals
                .iter()
                .enumerate()
                .filter(|(_, l)| l.closure)
                .map(|(i, _)| i as Reg)
                .collect(),
            ..Code::default()
        },
        lambdas,
        scratch: 0,
        release: Vec::new(),
    };
    let mut offsets = Vec::new();
    for i in 0..g.blocks.len() {
        offsets.push(c.code.ops.len() as u32);
        c.block(g, i);
    }
    for op in &mut c.code.ops {
        if let Some(t) = op.target() {
            *t = offsets[*t as usize];
        }
    }
    c.code.finish()
}

impl Code {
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
        self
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

fn matches_pattern(value: &Value, p: &Pattern) -> bool {
    match (p, value) {
        (Pattern::Any(_) | Pattern::Discard(..), _) | (Pattern::Unit, Value::Unit) => true,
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
    ownership: crate::ownership::State,
    // Saved registers that may hold closures, for capture tracking in later chunks.
    closure_regs: BTreeSet<Reg>,
    stack: Vec<Value>,
}

struct Frame<'a> {
    code: &'a Code,
    pc: usize,
    base: usize,
}

/// Compiles `program`, runs its zero-argument `main` function, and writes output to `out`.
///
/// Each `print` call writes a line immediately to `out`. When `main` returns a non-`()` value,
/// `eval` formats that value followed by a newline at the end.
///
/// # Errors
///
/// Returns [`DiagnosticKind::Entry`] when `main` is missing ([`EntryKind::MissingMain`]) or
/// declares parameters ([`EntryKind::InvalidMain`]). Returns [`DiagnosticKind::Runtime`] on
/// arithmetic traps, exceeding [`MAX_CALL_DEPTH`], or an I/O failure on `out` (located at the
/// failing `print` call or `main` body, leaving any earlier lines written).
///
/// ```
/// let program = mutual::check("fn main() -> i32 { 20 + 22 }").unwrap();
/// let mut out = Vec::new();
/// mutual::eval(&program, &mut out).unwrap();
/// assert_eq!(out, b"42\n");
/// ```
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
        for f in functions {
            let graph = cfg::function(types, f);
            Rc::make_mut(&mut self.functions).push(Rc::new(generate(&graph, &mut self.lambdas)));
        }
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
        let mut locals: Vec<_> = (0..self.stack.len())
            .map(|i| cfg::Local {
                saved: true,
                closure: self.closure_regs.contains(&(i as Reg)),
                ..cfg::Local::default()
            })
            .collect();
        for l in &self.scope {
            locals[l.reg as usize] = cfg::local(types, Some(&l.name), l.type_id, l.unset, true);
        }
        let first = locals.len();
        let graph = cfg::chunk(types, block, locals);
        let ownership = crate::ownership::check(&graph, self.ownership.clone())?;
        for (i, l) in graph
            .locals
            .iter()
            .enumerate()
            .skip(first)
            .filter(|(_, l)| l.saved)
        {
            self.scope.push(Local {
                type_id: l.type_id.expect("saved binding"),
                name: l.name.as_deref().unwrap().into(),
                reg: i as Reg,
                unset: l.unset,
            });
        }
        let closure_regs = self
            .scope
            .iter()
            .filter(|l| graph.locals[l.reg as usize].closure)
            .map(|l| l.reg)
            .collect();
        let code = generate(&graph, &mut self.lambdas);
        let value = code.run(&self.functions, &self.lambdas, &mut self.stack, out)?;
        let keep = self
            .scope
            .iter()
            .map(|l| l.reg as usize + 1)
            .max()
            .unwrap_or(0);
        self.stack.truncate(keep);
        let echo = !matches!(value, Value::Unit);
        if echo {
            writeln!(out, "{value}").map_err(|_| runtime(RuntimeKind::Output, block.span))?;
        }
        self.ownership = ownership;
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
        self.ownership.retain(|id| live[id as usize]);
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
        // `Code::finish` prove every register operand is below `code.registers`, every jump lands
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
        // xxx: 연산마다 실행 중 정수 타입을 판별한다. 타입이 정해진 연산으로 내리는 일은 이후 단계에서 다룬다.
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
    fn repl_commits_moves_only_after_success() {
        let mut session = crate::ReplSession::default();
        let mut out = Vec::new();
        let parse = |s| syntax::parse_submission(s).into_result().unwrap();
        for src in [
            "mut p: (Box<u8>, Box<u8>)",
            "p := (box(1), box(2))",
            "x = p.0",
        ] {
            session.submit(parse(src), &mut out).unwrap();
        }
        let err = session
            .submit(parse("y = p.1; print(p)"), &mut out)
            .unwrap_err();
        let diag = &err.diagnostics[0];
        assert_eq!(diag.kind, DiagnosticKind::Ownership);
        assert_eq!(&err.source[diag.span.unwrap()], "p");
        let (site, label) = diag.related.unwrap();
        assert_eq!(usize::from(site.start()), err.source.find("p.0").unwrap());
        assert_eq!(label, "value moved here");
        let err = session
            .submit(parse("y = p.1; 255u8 + 1"), &mut out)
            .unwrap_err();
        assert_eq!(
            err.diagnostics[0].kind,
            DiagnosticKind::Runtime(RuntimeKind::Overflow)
        );
        session
            .submit(parse("print(p.1); p.0 := x; q = p"), &mut out)
            .unwrap();
        let p = session.vm.scope.iter().find(|l| &*l.name == "p").unwrap();
        assert!(matches!(session.vm.stack[p.reg as usize], Value::Uninit));
        assert_eq!(
            session
                .submit(parse("p"), &mut out)
                .unwrap_err()
                .diagnostics[0]
                .kind,
            DiagnosticKind::Ownership
        );
        session.submit(parse("print(q)"), &mut out).unwrap();
        assert_eq!(out, b"2\n(1, 2)\n");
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
    fn returning_releases_a_capture_declared_before_assignment() {
        let vm = compiled(
            "fn main() -> i32 {
            mut f: () -> i32
            { x = 42i32; f := () -> x }
            g = () -> f()
            return g()
        }",
        );
        let mut stack = Vec::new();
        let value = vm.functions[0]
            .run(&vm.functions, &vm.lambdas, &mut stack, &mut Vec::new())
            .unwrap();
        assert_eq!(value.to_string(), "42");
        assert!(!stack.iter().any(|v| matches!(v, Value::Closure(_))));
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
