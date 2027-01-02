//! Compiles checked functions to register bytecode, then runs it with an explicit call stack.
//!
//! Every local lives in a fixed register of its frame, so reads need no name lookup. Frames
//! share one value stack: a callee's registers start right after its callee slot, where the
//! caller placed the arguments, and the result replaces the callee slot.
use crate::cfg::{self, Action, Exit, Graph, Input, Operand, Place, Projection, Rhs};
use crate::summary::Summaries;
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
    /// An array index lies outside its fixed extent.
    IndexOutOfBounds,
    /// The VM cannot allocate the requested array.
    ArrayTooLarge,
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
    /// The program explicitly called `panic`.
    Panic,
}

impl fmt::Display for RuntimeKind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Overflow => "integer overflow",
            Self::IndexOutOfBounds => "array index out of bounds",
            Self::ArrayTooLarge => "array exceeds allocation capacity",
            Self::DivisionByZero => "division by zero",
            Self::InvalidShift => "shift amount is outside the integer width",
            Self::StackOverflow => "call depth limit exceeded",
            Self::Uninitialized => "read of an uninitialized local",
            Self::InvalidValue => "unexpected value",
            Self::Output => "failed to write output",
            Self::Panic => "explicit panic",
        })
    }
}

#[cold]
#[inline(never)]
fn runtime(kind: RuntimeKind, span: TextRange) -> Diagnostic {
    runtime_message(kind, span, kind.to_string())
}

#[cold]
#[inline(never)]
fn runtime_message(kind: RuntimeKind, span: TextRange, message: String) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Runtime(kind), span, message)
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
    cursor: usize,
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
    Integer(Integer),
    Bool(bool),
    Unit,
    // xxx: 현재 Uninit, Check, Clear로 실행 중 초기화를 검사한다. 정적 초기화 분석은 3단계에서 다룬다.
    /// A declared local that has not been assigned yet.
    Uninit,
    Function(u32),
    Builtin(Builtin),
    Product(Rc<Product>),
    Closure(Rc<Closure>),
    RootView(usize),
    FieldView {
        slot: u32,
        index: u32,
    },
    ViewPath(Rc<FieldPath>),
}
const _: () = assert!(std::mem::size_of::<Value>() <= 16);

struct FieldPath {
    slot: usize,
    fields: Box<[usize]>,
}

impl Value {
    fn view_slot(&self) -> Option<usize> {
        match self {
            Self::RootView(slot) => Some(*slot),
            Self::FieldView { slot, .. } => Some(*slot as usize),
            Self::ViewPath(path) => Some(path.slot),
            _ => None,
        }
    }

    fn view_fields(&self) -> impl Iterator<Item = usize> + '_ {
        let (one, rest): (_, &[usize]) = match self {
            Self::FieldView { index, .. } => (Some(*index as usize), &[]),
            Self::ViewPath(path) => (None, &path.fields),
            _ => (None, &[]),
        };
        one.into_iter().chain(rest.iter().copied())
    }

    fn referent<'a>(&self, stack: &'a [Value]) -> Option<&'a Value> {
        fields_at(stack.get(self.view_slot()?)?, self.view_fields())
    }
}

struct Resolved<'a> {
    slot: usize,
    parent: Option<&'a Value>,
}

impl Resolved<'_> {
    fn borrow(&self, suffix: &[usize]) -> Value {
        if suffix.is_empty() {
            return self.parent.cloned().unwrap_or(Value::RootView(self.slot));
        }
        if let (None | Some(Value::RootView(_)), [index]) = (self.parent, suffix) {
            if let (Ok(slot), Ok(index)) = (u32::try_from(self.slot), u32::try_from(*index)) {
                return Value::FieldView { slot, index };
            }
        }
        let prefix = self.parent.into_iter().flat_map(Value::view_fields);
        Value::ViewPath(Rc::new(FieldPath {
            slot: self.slot,
            fields: prefix.chain(suffix.iter().copied()).collect(),
        }))
    }
}

fn fields_at(mut value: &Value, fields: impl Iterator<Item = usize>) -> Option<&Value> {
    for index in fields {
        let Value::Product(product) = value else {
            return None;
        };
        value = product.fields.get(index)?;
    }
    Some(value)
}

// A dereference starts a new suffix on an existing address. The VM reuses the suffix buffer.
fn resolve<'a>(
    base: usize,
    root: Reg,
    path: &[Projection],
    stack: &'a [Value],
    suffix: &mut Vec<usize>,
) -> Option<Resolved<'a>> {
    let mut place = Resolved {
        slot: base + root as usize,
        parent: None,
    };
    suffix.clear();
    for projection in path {
        match projection {
            Projection::Index { register } => {
                let Value::Integer(n) =
                    stack.get(base + register.expect("wildcard index in bytecode") as usize)?
                else {
                    return None;
                };
                suffix.push(n.bits() as usize);
            }
            Projection::Field(i) => suffix.push(*i),
            Projection::Deref => {
                let fields = place
                    .parent
                    .into_iter()
                    .flat_map(Value::view_fields)
                    .chain(suffix.iter().copied());
                let view = fields_at(stack.get(place.slot)?, fields)?;
                place = Resolved {
                    slot: view.view_slot()?,
                    parent: Some(view),
                };
                suffix.clear();
            }
        }
    }
    Some(place)
}

fn place_mut<'a>(
    base: usize,
    root: Reg,
    path: &[Projection],
    stack: &'a mut [Value],
    suffix: &mut Vec<usize>,
) -> Result<&'a mut Value, RuntimeKind> {
    let place = resolve(base, root, path, stack, suffix).ok_or(RuntimeKind::InvalidValue)?;
    let root = place.slot;
    let parent = place.parent.cloned();
    let fields = parent
        .iter()
        .flat_map(Value::view_fields)
        .chain(suffix.iter().copied());
    field_mut(
        stack.get_mut(root).ok_or(RuntimeKind::InvalidValue)?,
        fields,
    )
}

struct DisplayValue<'a>(&'a Value, &'a [Value]);

impl<'a> fmt::Display for DisplayValue<'a> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let resolve = |v: &'a Value| match v.view_slot() {
            Some(_) => v.referent(self.1),
            None => Some(v),
        };
        let product = |v| match resolve(v)? {
            Value::Product(p) => Some((&*p.shape, p.fields.as_slice())),
            _ => None,
        };
        let leaf = |v, f: &mut fmt::Formatter<'_>| match resolve(v) {
            Some(Value::Integer(n)) => n.value().fmt(f),
            Some(Value::Bool(b)) => b.fmt(f),
            Some(Value::Unit) => f.write_str("()"),
            Some(Value::Function(_) | Value::Closure(_) | Value::Builtin(_)) => f.write_str("<fn>"),
            _ => Err(fmt::Error),
        };
        match product(self.0) {
            Some((shape, fields)) => shape.display_with(fields, f, product, leaf),
            None => leaf(self.0, f),
        }
    }
}

#[inline(always)]
fn field_mut(
    mut slot: &mut Value,
    path: impl Iterator<Item = usize>,
) -> Result<&mut Value, RuntimeKind> {
    for i in path {
        if matches!(slot, Value::Uninit) {
            return Err(RuntimeKind::Uninitialized);
        }
        let Value::Product(p) = slot else {
            return Err(RuntimeKind::InvalidValue);
        };
        slot = &mut Rc::make_mut(p).fields[i];
    }
    Ok(slot)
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
    CheckedIndex(Reg, Reg, usize),
    Index(Reg, Reg, Reg),
    Repeat {
        dst: Reg,
        element: Reg,
        len: usize,
        shape: u32,
    },
    Len(Reg, Reg),
    Field(Reg, Reg, usize),
    Deref(Reg, Reg),
    Borrow(Reg, Reg, u32),
    StoreView(Reg, Reg, u32),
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
    Print(Reg, Reg),
    Ret(Reg),
    TakeField(Reg, Reg, u32),
    TakePlace(Reg, Reg, u32),
    Next {
        state: Reg,
        item: Reg,
        exhausted: u32,
    },
}

impl Op {
    fn target(&mut self) -> Option<&mut u32> {
        match self {
            Op::Next { exhausted: t, .. }
            | Op::Jump(t)
            | Op::JumpIf(.., t)
            | Op::JumpCmp(.., t)
            | Op::JumpCmpImm(.., t) => Some(t),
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
            | Op::Ret(d) => [Some(d), None, None],
            Op::Next {
                item: d, state: s, ..
            }
            | Op::Print(d, s)
            | Op::TakePlace(d, s, _)
            | Op::TakeField(d, s, _)
            | Op::Borrow(d, s, _)
            | Op::StoreView(d, s, _)
            | Op::Deref(d, s)
            | Op::CheckedIndex(d, s, _)
            | Op::Len(d, s)
            | Op::Repeat {
                dst: d, element: s, ..
            }
            | Op::Field(d, s, _)
            | Op::Matches(d, s, _)
            | Op::StorePath(d, s, _)
            | Op::Make(d, s, ..)
            | Op::Move(d, s)
            | Op::Unary(_, d, s)
            | Op::ArithImm(_, d, s, _)
            | Op::CmpImm(_, d, s, _)
            | Op::JumpCmp(_, d, s, ..) => [Some(d), Some(s), None],
            Op::Index(d, a, b) | Op::Arith(_, d, a, b) | Op::Cmp(_, d, a, b) => {
                [Some(d), Some(a), Some(b)]
            }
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
    view_paths: Vec<Box<[Projection]>>,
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
            Input::Move(p) if !p.1.is_empty() => Op::TakePlace(dst, p.0, self.view_path(p)),
            Input::Read(p) | Input::Move(p) => {
                let mut from = p.0;
                for &field in &p.1 {
                    let op = match field {
                        Projection::Index { register } => {
                            Op::Index(dst, from, register.expect("wildcard index in CFG"))
                        }
                        Projection::Field(i) => Op::Field(dst, from, i),
                        Projection::Deref => Op::Deref(dst, from),
                    };
                    self.emit(op, [span, *source, *source]);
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

    // Scalar operator inputs need no scratch-register release, even when projected from a product.
    fn stage(&mut self, v: &Operand, owner: Option<&Graph>) -> Reg {
        let r = self.slot();
        self.put(r, v, v.1);
        if matches!(&v.0, Input::Read(p) | Input::Move(p) if owner.is_some_and(|g|g.locals[p.0 as usize].closure))
        {
            self.release.push(r);
        }
        r
    }

    fn read(&mut self, v: &Operand, owner: Option<&Graph>) -> Reg {
        match &v.0 {
            Input::Read(p) if p.1.is_empty() => p.0,
            _ => self.stage(v, owner),
        }
    }

    fn window(&mut self, args: &[Operand], g: &Graph) {
        for arg in args {
            self.stage(arg, Some(g));
        }
    }

    fn view_path(&mut self, p: &Place) -> u32 {
        let i = self.code.view_paths.len();
        self.code.view_paths.push(p.1.as_slice().into());
        i as u32
    }

    fn shape(&mut self, shape: &Shape) -> u32 {
        let id = self.code.shapes.len() as u32;
        self.code.shapes.push(Rc::new(shape.clone()));
        id
    }

    fn assign(&mut self, dst: Reg, rhs: &Rhs, span: TextRange, g: &Graph) {
        let (op, spans) = match rhs {
            Rhs::Use(v) | Rhs::IntoIter(v) => return self.put(dst, v, span),
            Rhs::Freeze(_) => return,
            Rhs::Borrow(_mode, p) => (Op::Borrow(dst, p.0, self.view_path(p)), [span; 3]),
            Rhs::CheckedIndex { index, len } => (
                Op::CheckedIndex(dst, self.read(index, None), *len),
                [span; 3],
            ),
            Rhs::Repeat { element, len } => (
                Op::Repeat {
                    dst,
                    element: self.read(element, None),
                    len: *len,
                    shape: self.shape(&Shape::Array),
                },
                [span; 3],
            ),
            Rhs::Len(v) => (Op::Len(dst, self.read(v, None)), [span; 3]),
            Rhs::Uninit => (Op::Clear(dst), [span; 3]),
            Rhs::Unary(op, v) => (Op::Unary(*op, dst, self.read(v, None)), [span, v.1, v.1]),
            Rhs::Binary(op, a, b) => {
                let left = self.read(a, None);
                let op = match (op, &b.0) {
                    (BinOp::Arith(op), Input::Int(n)) => Op::ArithImm(*op, dst, left, *n),
                    (BinOp::Cmp(op), Input::Int(n)) => Op::CmpImm(*op, dst, left, *n),
                    (BinOp::Arith(op), _) => Op::Arith(*op, dst, left, self.read(b, None)),
                    (BinOp::Cmp(op), _) => Op::Cmp(*op, dst, left, self.read(b, None)),
                    _ => unreachable!(),
                };
                (op, [span, a.1, b.1])
            }
            Rhs::Matches(v, p) => {
                let r = self.read(v, Some(g));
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
                let id = self.shape(shape);
                let base = if args.is_empty() { dst } else { start };
                (Op::Make(dst, base, args.len() as u32, id), [span; 3])
            }
            Rhs::Print(arg) => (
                Op::Print(dst, self.read(arg, Some(g))),
                [span, arg.1, arg.1],
            ),
            Rhs::Call(callee, args) => {
                let slot = self.slot();
                let call = match callee.0 {
                    Input::Function(f) => Op::CallFunction(slot, f),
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
                Action::DiscardLinear(_) | Action::CheckDrop(_) => {}
                Action::Unpack { root, fields } => {
                    for field in fields {
                        let path = self.code.paths.len() as u32;
                        self.code.paths.push(field.path.as_slice().into());
                        self.emit(Op::TakeField(field.binding, *root, path), [*span; 3]);
                    }
                    self.emit(Op::Clear(*root), [*span; 3]);
                }
                Action::DropRest(id) => self.emit(Op::Clear(*id), [*span; 3]),
                Action::Drop(id) => {
                    if g.locals[*id as usize].closure {
                        self.emit(Op::Unit(*id), [*span; 3]);
                    }
                }
                Action::Assign { dst: p, rhs, .. } if p.1.is_empty() => {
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
                Action::Assign {
                    dst: p,
                    rhs: Rhs::Use(v),
                    ..
                } => {
                    let src = self.read(v, Some(g));
                    let fields =
                        p.1.iter()
                            .map(|p| match p {
                                Projection::Field(i) => Some(*i),
                                _ => None,
                            })
                            .collect::<Option<Box<[_]>>>();
                    let op = match fields {
                        Some(path) => {
                            let index = self.code.paths.len() as u32;
                            self.code.paths.push(path);
                            Op::StorePath(p.0, src, index)
                        }
                        None => Op::StoreView(p.0, src, self.view_path(p)),
                    };
                    self.emit(op, [*span, v.1, v.1]);
                }
                Action::Assign { .. } => unreachable!("projected assignment takes an operand"),
            }
            self.clear(*span);
        }
        self.scratch = base;
        let (exit, span) = b.exit.as_ref().expect("terminated block");
        match exit {
            Exit::Next {
                state,
                item,
                body,
                exhausted,
                ..
            } => {
                self.emit(
                    Op::Next {
                        state: *state,
                        item: *item,
                        exhausted: *exhausted as u32,
                    },
                    [*span; 3],
                );
                if *body != i + 1 {
                    self.emit(Op::Jump(*body as u32), [*span; 3]);
                }
            }
            Exit::Goto(to) if *to == i + 1 => {}
            Exit::Goto(to) => self.emit(Op::Jump(*to as u32), [*span; 3]),
            Exit::Fail(kind) => self.emit(Op::Fail(*kind), [*span; 3]),
            Exit::Return(v) => {
                let r = self.read(v, Some(g));
                self.emit(Op::Ret(r), [*span, v.1, v.1]);
            }
            Exit::If(v, y, n) => {
                let r = self.read(v, Some(g));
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
        (Pattern::Any(_) | Pattern::Discard(..), _) | (Pattern::Unit(_), Value::Unit) => true,
        (Pattern::Integer(n, ..), Value::Integer(v)) => *n == v.value(),
        (Pattern::Bool(b, _), Value::Bool(v)) => b == v,
        (Pattern::Product(s, ps, _), Value::Product(v)) => {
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
        writeln!(out, "{}", DisplayValue(&value, &vm.stack))
            .map_err(|_| runtime(RuntimeKind::Output, main.body.span))?;
    }
    Ok(())
}

impl Vm {
    pub(crate) fn function_count(&self) -> usize {
        self.functions.len()
    }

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
        summaries: &Summaries,
        out: &mut dyn Write,
    ) -> Result<bool, Diagnostic> {
        // The chunk only pushes onto the saved scope, so truncation restores it.
        let scope = self.scope.len();
        let stack = self.stack.clone();
        let lambdas = self.lambdas.len();
        self.run_statements(block, types, summaries, out)
            .inspect_err(|_| {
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
        summaries: &Summaries,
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
        let ownership =
            crate::ownership::check(types, summaries, &graph, self.ownership.clone())?.state;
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
            writeln!(out, "{}", DisplayValue(&value, &self.stack))
                .map_err(|_| runtime(RuntimeKind::Output, block.span))?;
        }
        // A stale view must no longer keep its former owner reachable.
        for slot in ownership.invalid.keys() {
            let fields = slot.1.iter().map(|p| match p {
                Projection::Field(i) => *i,
                _ => unreachable!("saved views occupy locals or tuple fields"),
            });
            if let Ok(v) = field_mut(&mut self.stack[slot.0 as usize], fields) {
                *v = Value::Uninit;
            }
        }
        self.ownership = ownership;
        self.closure_regs = closure_regs;
        self.release_unreachable(types);
        Ok(echo)
    }

    /// Drops values no name can reach, such as shadowed bindings and destructured temporaries.
    /// Closures keep their own copies of captured values.
    fn release_unreachable(&mut self, types: &infer::Checked) {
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
        let mut pending = Vec::new();
        for local in &self.scope {
            debug_assert!(
                (local.reg as usize) < live.len(),
                "saved register outside stack"
            );
            live[local.reg as usize] = true;
            if !types.referents(local.type_id).is_empty() {
                pending.push(&self.stack[local.reg as usize]);
            }
        }
        while let Some(v) = pending.pop() {
            if let Some(slot) = v.view_slot() {
                debug_assert!(slot < live.len(), "saved view owner outside stack");
                if !live.get(slot).copied().unwrap_or(true) {
                    live[slot] = true;
                    pending.push(&self.stack[slot]);
                }
            } else if let Value::Product(p) = v {
                if *p.shape == Shape::Tuple {
                    pending.extend(&p.fields);
                }
            }
        }
        let retained = |id: Reg| {
            debug_assert!(
                (id as usize) < live.len(),
                "retained register outside stack"
            );
            live[id as usize]
        };
        self.ownership.retain(retained);
        self.closure_regs.retain(|&r| retained(r));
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
        let mut suffix = Vec::new();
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
                    Err(kind) => {
                        let message = arithmetic::describe(kind, $op, $a, $b);
                        return Err(runtime_message(kind, code.spans[pc - 1][0], message));
                    }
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
                Op::TakeField(dst, root, path) => {
                    let slot = field_mut(
                        &mut regs[root as usize],
                        code.paths[path as usize].iter().copied(),
                    )
                    .map_err(|k| runtime(k, code.spans[pc - 1][0]))?;
                    let value = std::mem::replace(slot, Value::Uninit);
                    set!(dst, value);
                }
                Op::TakePlace(dst, root, path) => {
                    let slot = place_mut(
                        base,
                        root,
                        &code.view_paths[path as usize],
                        stack,
                        &mut suffix,
                    )
                    .map_err(|k| runtime(k, code.spans[pc - 1][0]))?;
                    let value = std::mem::replace(slot, Value::Uninit);
                    regs = &mut stack[base..];
                    set!(dst, value);
                }
                Op::Next {
                    state,
                    item,
                    exhausted,
                } => {
                    let Value::Product(p) = &mut regs[state as usize] else {
                        fail!(RuntimeKind::InvalidValue, 0)
                    };
                    let p = Rc::make_mut(p);
                    if let Some(slot) = p.fields.get_mut(p.cursor) {
                        p.cursor += 1;
                        set!(item, std::mem::replace(slot, Value::Uninit));
                    } else {
                        pc = exhausted as usize;
                    }
                }
                Op::Make(d, start, count, i) => {
                    let values = regs[start as usize..start as usize + count as usize].to_vec();
                    set!(
                        d,
                        Value::Product(Rc::new(Product {
                            cursor: 0,
                            shape: code.shapes[i as usize].clone(),
                            fields: values
                        }))
                    );
                }
                Op::Borrow(d, r, i) => {
                    let Some(parent) =
                        resolve(base, r, &code.view_paths[i as usize], stack, &mut suffix)
                    else {
                        fail!(RuntimeKind::InvalidValue, 0)
                    };
                    debug_assert!(
                        parent.slot < base + code.registers as usize,
                        "borrow owner outside frame"
                    );
                    let view = parent.borrow(&suffix);
                    regs = &mut stack[base..];
                    set!(d, view);
                }
                Op::Deref(d, r) => {
                    read!(r, 1);
                    let Some(v) = stack[base + r as usize].referent(stack).cloned() else {
                        fail!(RuntimeKind::InvalidValue, 0)
                    };
                    regs = &mut stack[base..];
                    set!(d, v);
                }
                Op::CheckedIndex(d, r, len) => {
                    let Value::Integer(n) = read!(r, 1) else {
                        fail!(RuntimeKind::InvalidValue, 0)
                    };
                    if n.value() < 0 || n.value() >= len as i128 {
                        let message =
                            format!("index {} is out of bounds for length {len}", n.value());
                        let kind = RuntimeKind::IndexOutOfBounds;
                        return Err(runtime_message(kind, code.spans[pc - 1][0], message));
                    }
                    set!(d, Value::Integer(*n));
                }
                Op::Index(d, r, i) => {
                    let (Value::Product(p), Value::Integer(n)) = (read!(r, 1), read!(i, 2)) else {
                        fail!(RuntimeKind::InvalidValue, 0)
                    };
                    set!(d, p.fields[n.bits() as usize].clone());
                }
                Op::Len(d, r) => {
                    let Value::Product(p) = read!(r, 1) else {
                        fail!(RuntimeKind::InvalidValue, 0)
                    };
                    set!(
                        d,
                        Value::Integer(Integer::from_bits(
                            infer::IntTy::Usize,
                            p.fields.len() as u64
                        ))
                    );
                }
                Op::Repeat {
                    dst: d,
                    element: r,
                    len,
                    shape,
                } => {
                    let mut fields = Vec::new();
                    if fields.try_reserve_exact(len).is_err() {
                        fail!(RuntimeKind::ArrayTooLarge, 0);
                    }
                    fields.resize(len, read!(r, 1).clone());
                    set!(
                        d,
                        Value::Product(Rc::new(Product {
                            cursor: 0,
                            shape: code.shapes[shape as usize].clone(),
                            fields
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
                Op::StoreView(r, s, path) => {
                    let value = read!(s, 1).clone();
                    *place_mut(base, r, &code.view_paths[path as usize], stack, &mut suffix)
                        .map_err(|k| runtime(k, code.spans[pc - 1][0]))? = value;
                    regs = &mut stack[base..];
                }
                Op::StorePath(root, src, path) => {
                    let value = read!(src, 1).clone();
                    let fields = &code.paths[path as usize];
                    let target = match **fields {
                        [i] => field_mut(&mut regs[root as usize], std::iter::once(i)),
                        _ => field_mut(&mut regs[root as usize], fields.iter().copied()),
                    }
                    .map_err(|k| runtime(k, code.spans[pc - 1][0]))?;
                    *target = value;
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
                            Err(kind) => {
                                let message = arithmetic::describe_negation(kind, *n);
                                return Err(runtime_message(kind, code.spans[pc - 1][0], message));
                            }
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
                Op::Print(dst, arg) => {
                    read!(arg, 1);
                    writeln!(out, "{}", DisplayValue(&stack[base + arg as usize], stack))
                        .map_err(|_| runtime(RuntimeKind::Output, code.spans[pc - 1][0]))?;
                    regs = &mut stack[base..];
                    set!(dst, Value::Unit);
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
                                    cursor: 0,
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
                            writeln!(out, "{}", DisplayValue(&stack[base + r + 1], stack))
                                .map_err(|_| runtime(RuntimeKind::Output, code.spans[pc - 1][0]))?;
                            regs = &mut stack[base..];
                            regs[r] = Value::Unit;
                            continue;
                        }
                        Value::Builtin(Builtin::Panic) => fail!(RuntimeKind::Panic, 0),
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
            DisplayValue(
                &vm.functions[0]
                    .run(&vm.functions, &vm.lambdas, &mut vm.stack, &mut Vec::new())
                    .unwrap(),
                &vm.stack
            )
            .to_string(),
            "17"
        );
        vm.compile(second, &program.types);
        assert_eq!(
            DisplayValue(
                &vm.functions[1]
                    .run(&vm.functions, &vm.lambdas, &mut vm.stack, &mut Vec::new())
                    .unwrap(),
                &vm.stack
            )
            .to_string(),
            "42"
        );
    }

    #[test]
    fn repl_retains_shadowed_view_owners_and_rolls_back_writes() {
        let mut session = crate::ReplSession::default();
        let mut out = Vec::new();
        let mut submit =
            |s| session.submit(syntax::parse_submission(s).into_result().unwrap(), &mut out);
        for s in ["mut n = 3u8", "t = (&mut n,)"] {
            submit(s).unwrap();
        }
        let err = submit("n := 9; print(t)").unwrap_err();
        let d = &err.diagnostics[0];
        assert_eq!(d.kind, crate::DiagnosticKind::Ownership);
        assert_eq!(&err.source[d.notes[0].0], "&mut n");
        assert!(submit("n := 9; 255u8 + 1").is_err());
        submit("n = false").unwrap();
        assert!(submit("*(t.0) := 7; 255u8 + 1").is_err());
        submit("print(t); *(t.0) := 5; print(t)").unwrap();
        assert_eq!(out, b"(3,)\n(5,)\n");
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
        let (site, label) = &diag.notes[0];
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
        assert_eq!(DisplayValue(&value, &stack).to_string(), "42");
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
