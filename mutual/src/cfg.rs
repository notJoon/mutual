//! Lowers checked expressions to basic blocks with explicit storage lifetimes.
//!
//! Both [`crate::ownership`] and [`crate::eval`] consume this graph. Deciding `Read` versus
//! `Move`, explicit `Drop` edges, and `CheckDrop` barriers here keeps runtime execution free of
//! ownership bookkeeping beyond clearing moved whole-local registers.
use crate::RuntimeKind;
use infer::hir::{
    self, ArithOp, Arm, BinOp, Bound, Builtin, Expr, ExprId, ExprKind as E, LogicOp, Params,
    Pattern, Stmt,
};
use infer::{integer::Integer, Adjustment, Checked, Grade, InferredType as T, Mode};
use std::collections::{BTreeMap, BTreeSet};
use syntax::{TextRange, TextSize};
use {Action::*, Exit::*, Input::*, Rhs::*};

pub(crate) type Id = u32;
type BlockId = usize;
type Binding = Bound<String>;

#[derive(Debug, Clone, Default)]
pub(crate) struct Local {
    /// The binding name, or `None` for a temporary.
    pub name: Option<String>,
    /// Bound to a name that lowering introduced, so diagnostics describe it as a temporary.
    pub hidden: bool,
    /// May hold a non-scalar value, so dropping the local must clear its register.
    pub closure: bool,
    /// Ownership grade after inference.
    pub grade: Grade,
    /// Key for the type in Checked, also retained by saved REPL bindings.
    pub type_id: Option<ExprId>,
    /// Mode of a compiler-generated view.
    pub view: Option<Mode>,
    /// Static callee and parameter index when this temporary forms a call argument view.
    pub argument: Option<(Id, Id)>,
    /// Cleanup for an iterator or a loan that lasts until scope exit.
    pub scope: Option<ScopeRole>,
    /// Declared without a value (`mut x: T`), so reads check initialization at runtime.
    pub unset: bool,
    /// Persists across REPL submissions and receives neither `Live` nor `Drop`.
    pub saved: bool,
}

pub(crate) fn local(t: &Checked, n: Option<&str>, s: ExprId, unset: bool, saved: bool) -> Local {
    Local {
        name: n.map(Into::into),
        hidden: false,
        closure: closure(t.type_at(s)),
        grade: t.grade(s),
        type_id: Some(s),
        view: None,
        argument: None,
        scope: None,
        unset,
        saved,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Projection {
    Field(usize),
    Index { register: Option<Id> },
    Deref,
}

/// A local followed by field, index, and dereference projections.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Place(pub Id, pub Vec<Projection>);

impl Place {
    /// Erases graph-local index registers for use in a function summary.
    pub fn canonical(&self) -> Self {
        let mut place = self.clone();
        for projection in &mut place.1 {
            if let Projection::Index { register } = projection {
                *register = None;
            }
        }
        place
    }

    pub fn deref_prefixes(&self) -> impl Iterator<Item = Place> + '_ {
        self.1
            .iter()
            .enumerate()
            .filter(|(_, proj)| **proj == Projection::Deref)
            .map(|(i, _)| Place(self.0, self.1[..i].to_vec()))
    }

    pub fn overlaps(&self, other: &Self) -> bool {
        self.contains(other) || other.contains(self)
    }

    pub fn contains(&self, other: &Self) -> bool {
        self.0 == other.0
            && self.1.len() <= other.1.len()
            && self.1.iter().zip(&other.1).all(|(a, b)| {
                matches!((a, b), (Projection::Index { .. }, Projection::Index { .. })) || a == b
            })
    }
}

/// A place input either reads its value or moves it, making that path unavailable.
#[derive(Debug, Clone)]
pub(crate) enum Input {
    Read(Place),
    Move(Place),
    Int(Integer),
    Bool(bool),
    Unit,
    Function(Id),
    Builtin(Builtin),
}

/// An input and the source range used to report runtime errors when reading it.
#[derive(Debug, Clone)]
pub(crate) struct Operand(pub Input, pub TextRange);

fn read_id(id: Id, span: TextRange) -> Operand {
    Operand(Read(Place(id, vec![])), span)
}

#[derive(Debug)]
pub(crate) enum Rhs {
    Borrow(Mode, Place),
    /// Locks view storage in the checker without creating a runtime view.
    Freeze(Place),
    /// Takes the value of an operand.
    Use(Operand),
    /// Transfers an array into a consuming iterator in source order.
    IntoIter(Operand),
    CheckedIndex {
        index: Operand,
        len: usize,
    },
    Repeat {
        element: Operand,
        len: usize,
    },
    Len(Operand),
    Print(Operand),
    /// Marks a declaration without an initializer.
    Uninit,
    /// Constructs a value from its shape and fields in declaration order.
    Make(hir::Shape, Vec<Operand>),
    /// Applies a unary operator to its operand.
    Unary(hir::UnOp, Operand),
    /// Applies a binary operator to its left and right operands.
    Binary(BinOp, Operand, Operand),
    /// Tests whether the operand matches the pattern.
    Matches(Operand, Pattern),
    /// Creates a closure from its body and captured locals.
    Closure(Box<Graph>, Vec<Id>),
    /// Calls the first operand with the given arguments.
    Call(Operand, Vec<Operand>),
}

impl Rhs {
    pub fn operands(&self) -> impl Iterator<Item = &Operand> {
        let (first, rest): (Option<&Operand>, &[Operand]) = match self {
            Use(v)
            | IntoIter(v)
            | Len(v)
            | Print(v)
            | CheckedIndex { index: v, .. }
            | Repeat { element: v, .. }
            | Unary(_, v)
            | Matches(v, _) => (Some(v), &[]),
            Binary(_, a, b) => (Some(a), std::slice::from_ref(b)),
            Call(f, xs) => (Some(f), xs),
            Make(_, xs) => (None, xs),
            Closure(..) | Borrow(..) | Freeze(_) | Uninit => (None, &[]),
        };
        first.into_iter().chain(rest)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum ScopeRole {
    Consume,
    Borrow,
    DerefPrefix(PrefixOrigin),
    GuardSubject,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum PrefixOrigin {
    Guard,
    PendingArgument,
}

impl ScopeRole {
    pub fn holds_loan(self) -> bool {
        self != Self::Consume
    }
}

#[derive(Debug)]
pub(crate) struct Transfer {
    pub path: Vec<usize>,
    pub binding: Id,
}

#[derive(Debug)]
pub(crate) enum Action {
    /// Marks the start of a local's lifetime in debug builds.
    #[cfg(debug_assertions)]
    Live(Id),
    /// In debug builds, marks the first local ID that must no longer be live.
    /// All live IDs must be below this bound.
    #[cfg(debug_assertions)]
    Scope(Id),
    /// Stores a value, implicitly dropping the previous value if initialized.
    Assign {
        dst: Place,
        rhs: Rhs,
        grade: Grade,
    },
    /// Ends a local's lifetime. An uninitialized local has no value to release.
    Drop(Id),
    Unpack {
        root: Id,
        fields: Vec<Transfer>,
    },
    DropRest(Id),
    DiscardLinear(Id),
    /// Statically rejects a live linear local on `_` discard, projected field overwrite, REPL
    /// shadowing, or an unconsumed REPL tail without clearing registers captured by closures.
    CheckDrop(Id),
}

#[derive(Debug)]
pub(crate) enum Exit {
    /// Jumps to the target block.
    Goto(BlockId),
    Next {
        len: usize,
        state: Id,
        item: Id,
        body: BlockId,
        exhausted: BlockId,
    },
    /// Jumps to the first target if the operand is true, or the second if false.
    If(Operand, BlockId, BlockId),
    /// Returns the operand to the caller.
    Return(Operand),
    /// Stops evaluation with the given runtime error.
    Fail(RuntimeKind),
}

impl Exit {
    pub fn successors(&self) -> Vec<BlockId> {
        match self {
            Goto(i) => vec![*i],
            If(_, a, b)
            | Next {
                body: a,
                exhausted: b,
                ..
            } => vec![*a, *b],
            Return(_) | Fail(_) => vec![],
        }
    }
}

#[derive(Debug, Default)]
pub(crate) struct Block {
    pub steps: Vec<(Action, TextRange)>,
    /// The terminator and its source range. Always `Some` in a finished graph.
    pub exit: Option<(Exit, TextRange)>,
}

/// A frame layout and the control flow of one function, lambda or submission.
#[derive(Debug, Default)]
pub(crate) struct Graph {
    pub locals: Vec<Local>,
    pub blocks: Vec<Block>,
    pub field_names: BTreeMap<Place, String>,
    pub result: Id,
    pub entry_span: TextRange,
}

impl Graph {
    /// Writes a place as source syntax, or returns `None` for a temporary, including a hidden
    /// local, or an index whose value is unknown. A view followed by a field or index is written
    /// as the automatic dereference.
    pub fn name(&self, p: &Place) -> Option<String> {
        let local = &self.locals[p.0 as usize];
        let mut name = local.name.clone().filter(|_| !local.hidden)?;
        let mut derefs = 0;
        for (i, proj) in p.1.iter().enumerate() {
            match proj {
                Projection::Deref => {
                    derefs += 1;
                    continue;
                }
                Projection::Field(n) => {
                    let label = self.field_names.get(&Place(p.0, p.1[..=i].to_vec()));
                    match label {
                        Some(label) => name = format!("{name}.{label}"),
                        None => name = format!("{name}.{n}"),
                    }
                }
                Projection::Index { register } => {
                    name = format!("{name}[{}]", self.index_text((*register)?)?);
                }
            }
            derefs = 0;
        }
        Some(format!("{}{name}", "*".repeat(derefs)))
    }

    /// Describes a place for a message, naming the array when an element index is unknown.
    pub fn describe(&self, p: &Place) -> String {
        if let Some(name) = self.name(p) {
            return format!("`{name}`");
        }
        let index =
            p.1.iter()
                .position(|q| matches!(q, Projection::Index { .. }));
        match index.and_then(|i| Some((i, self.name(&Place(p.0, p.1[..i].to_vec()))?))) {
            Some((i, base)) if i + 1 == p.1.len() => format!("an element of `{base}`"),
            Some((_, base)) => format!("part of an element of `{base}`"),
            None => "a temporary value".into(),
        }
    }

    // The written literal or named local that selected an element.
    fn index_text(&self, register: Id) -> Option<String> {
        let index = self
            .blocks
            .iter()
            .flat_map(|b| &b.steps)
            .find_map(|(a, _)| match a {
                Assign {
                    dst: Place(id, path),
                    rhs: CheckedIndex { index, .. },
                    ..
                } if *id == register && path.is_empty() => Some(index),
                _ => None,
            })?;
        match &index.0 {
            Int(n) => Some(n.value().to_string()),
            Read(p) => self.name(p),
            _ => None,
        }
    }

    /// Returns the borrowed source place of an argument view temporary.
    pub fn borrow_source(&self, mut id: Id) -> Option<&Place> {
        loop {
            self.locals.get(id as usize)?.argument?;
            let src = self
                .blocks
                .iter()
                .flat_map(|b| &b.steps)
                .find_map(|(a, _)| match a {
                    Assign {
                        dst: Place(dst, path),
                        rhs: Borrow(_, src),
                        ..
                    } if *dst == id && path.is_empty() => Some(src),
                    _ => None,
                })?;
            if let [Projection::Deref] = src.1.as_slice() {
                if self.locals[src.0 as usize].argument.is_some() {
                    id = src.0;
                    continue;
                }
            }
            return Some(src);
        }
    }

    /// Returns the edges that reach a block still on the depth-first path, closing a loop.
    pub fn back_edges(&self) -> BTreeSet<(BlockId, BlockId)> {
        let mut on_path = vec![None; self.blocks.len()];
        let mut back = BTreeSet::new();
        let mut stack = vec![(0, self.successors(0))];
        on_path[0] = Some(true);
        while let Some((from, next)) = stack.last_mut() {
            let from = *from;
            let Some(to) = next.pop() else {
                on_path[from] = Some(false);
                stack.pop();
                continue;
            };
            match on_path[to] {
                None => {
                    on_path[to] = Some(true);
                    stack.push((to, self.successors(to)));
                }
                Some(true) => _ = back.insert((from, to)),
                Some(false) => {}
            }
        }
        back
    }

    pub fn successors(&self, block: BlockId) -> Vec<BlockId> {
        self.blocks[block].exit.as_ref().unwrap().0.successors()
    }
}

/// Locates the last character of a span, such as the closing brace of a block.
pub(crate) fn last_char(span: TextRange) -> TextRange {
    if span.is_empty() {
        return span;
    }
    TextRange::new(span.end() - TextSize::from(1), span.end())
}

struct Builder<'a> {
    types: &'a Checked,
    saved: bool,
    graph: Graph,
    current: Option<BlockId>,
    live: Vec<Id>,
    names: Vec<(Binding, Place)>,
    loops: Vec<(usize, BlockId, BlockId)>,
}

fn closure(ty: Option<&T>) -> bool {
    !matches!(ty, Some(T::Integer(_) | T::Bool | T::Unit))
}

/// Builds a graph. Debug builds verify it and panic on a violation.
fn build(t: &Checked, locals: Vec<Local>, body: &Expr, saved: bool, entry: TextRange) -> Graph {
    debug_assert!(
        !hir::has_annotations(body),
        "type annotation reached CFG construction"
    );
    let mut b = Builder {
        types: t,
        saved,
        current: Some(0),
        graph: Graph::default(),
        live: vec![],
        names: vec![],
        loops: vec![],
    };
    b.graph.entry_span = entry;
    b.block();
    b.graph.result = locals.len() as Id;
    for l in locals {
        b.alloc(l);
    }
    let res = local(t, None, body.id, false, false);
    b.graph.locals.push(res);
    // A submission has no closing brace, so its exit sits just past the last statement.
    let exit = match body.kind {
        _ if saved => TextRange::empty(body.span.end()),
        E::Block(..) => last_char(body.span),
        _ => body.span,
    };
    b.ret(Some(body), exit, saved);
    #[cfg(debug_assertions)]
    b.graph.verify();
    b.graph
}

impl Builder<'_> {
    fn block(&mut self) -> BlockId {
        self.graph.blocks.push(Block::default());
        self.graph.blocks.len() - 1
    }

    fn step(&mut self, action: Action, span: TextRange) {
        if let Some(i) = self.current {
            self.graph.blocks[i].steps.push((action, span));
        }
    }

    fn end(&mut self, exit: Exit, span: TextRange) {
        if let Some(i) = self.current.take() {
            self.graph.blocks[i].exit = Some((exit, span));
        }
    }

    fn next(&mut self, exit: Exit, span: TextRange, at: BlockId) {
        self.end(exit, span);
        self.current = Some(at);
    }

    fn alloc(&mut self, l: Local) -> Id {
        let id = self.graph.locals.len() as Id;
        if !l.saved {
            #[cfg(debug_assertions)]
            self.step(Live(id), TextRange::default());
            self.live.push(id);
        }
        if let (Some(n), Some(ty)) = (&l.name, l.type_id) {
            self.names.push((Bound(ty, n.clone()), Place(id, vec![])));
        }
        self.graph.locals.push(l);
        id
    }

    fn slot(&mut self, source: ExprId) -> Id {
        self.alloc(local(self.types, None, source, false, false))
    }

    fn temp(&mut self, e: &Expr) -> Id {
        let id = self.slot(e.id);
        self.expr(e, Some(id));
        id
    }

    fn drops(&mut self, mark: usize, span: TextRange) {
        for i in (mark..self.live.len()).rev() {
            let id = self.live[i];
            let action = match self.graph.locals[id as usize].scope {
                Some(ScopeRole::Consume) => DropRest(id),
                _ => Drop(id),
            };
            self.step(action, span);
        }
    }

    fn leave(&mut self, mark: usize, span: TextRange) {
        self.drops(mark, span);
        self.live.truncate(mark);
        #[cfg(debug_assertions)]
        self.step(Scope(self.live.last().map_or(0, |&id| id + 1)), span);
    }

    fn resolve(&self, name: &str) -> Option<&(Binding, Place)> {
        self.names.iter().rev().find(|(n, _)| **n == name)
    }

    fn atomic(&mut self, e: &Expr) -> Option<Operand> {
        let v = match &e.kind {
            E::Integer { .. } => Int(self.types.literal(e.id)?),
            E::Bool(v) => Bool(*v),
            E::Unit => Unit,
            E::Var(_) if self.types.target(e.id).is_some() => {
                Function(self.types.target(e.id).unwrap() as Id)
            }
            E::Var(n) => self
                .resolve(n)
                .map(|(_, p)| Read(p.clone()))
                .or(Builtin::named(n).map(Builtin))?,
            E::Field(x, _) | E::Deref(x) => {
                if let Operand(Read(mut p), base) = self.atomic(x)? {
                    let span = self.project(e, &mut p, x, base);
                    return Some(Operand(Read(p), span));
                }
                return None;
            }
            _ => return None,
        };
        Some(Operand(v, e.span))
    }

    fn project(&mut self, e: &Expr, p: &mut Place, x: &Expr, base: TextRange) -> TextRange {
        if matches!(e.kind, E::Deref(_)) || self.types.adjustment(x.id) == Some(Adjustment::Deref) {
            p.1.push(Projection::Deref);
        }
        if let E::Index { index, .. } = &e.kind {
            let register = self.slot(index.id);
            let value = self.operand(index, false, false);
            self.assign(
                register,
                CheckedIndex {
                    index: value,
                    len: self.types.array_len(e.id).unwrap(),
                },
                index.span,
            );
            p.1.push(Projection::Index {
                register: Some(register),
            });
        }
        if let E::Field(_, label) = &e.kind {
            p.1.push(Projection::Field(self.types.field_index(e.id)));
            self.graph
                .field_names
                .entry(p.clone())
                .or_insert_with(|| label.clone());
        }
        if self.graph.locals[p.0 as usize].unset {
            return base;
        }
        e.span
    }

    fn place(&mut self, e: &Expr) -> (Place, TextRange) {
        if let Some(Operand(Read(p), span)) = self.atomic(e) {
            return (p, span);
        }
        match &e.kind {
            E::Field(x, _) | E::Index { base: x, .. } | E::Deref(x) => {
                let (mut p, base) = self.place(x);
                let span = self.project(e, &mut p, x, base);
                (p, span)
            }
            _ => (Place(self.temp(e), vec![]), e.span),
        }
    }

    fn value(&self, mut op: Operand, src: ExprId, take: bool) -> Operand {
        if let (true, Read(p)) = (take, &op.0) {
            if !(p.1.is_empty() && self.graph.locals[p.0 as usize].grade == Grade::Copy
                || !p.1.is_empty() && self.types.is_copy(src))
            {
                op.0 = Move(p.clone());
            }
        }
        op
    }

    fn adjusted_slot(&mut self, e: &Expr, adj: Adjustment) -> Id {
        let mut local = local(self.types, None, e.id, false, false);
        local.closure = true;
        local.grade = Grade::Copy;
        match adj {
            Adjustment::Borrow(mode) | Adjustment::Reborrow(mode) => {
                local.view = Some(mode);
                if mode == Mode::Mut {
                    local.grade = Grade::Affine;
                }
            }
            Adjustment::Deref => local.type_id = None, // The source type describes the view.
        }
        self.alloc(local)
    }

    fn adjusted_place(&mut self, e: &Expr, adj: Adjustment) -> Place {
        let (mut p, _) = self.place(e);
        if matches!(adj, Adjustment::Deref | Adjustment::Reborrow(_)) {
            p.1.push(Projection::Deref);
        }
        p
    }

    fn operand(&mut self, e: &Expr, snapshot: bool, take: bool) -> Operand {
        if let Some(adj) = self.types.adjustment(e.id) {
            let p = self.adjusted_place(e, adj);
            let rhs = match adj {
                Adjustment::Borrow(mode) | Adjustment::Reborrow(mode) => Borrow(mode, p),
                Adjustment::Deref => Use(Operand(Read(p), e.span)),
            };
            let id = self.adjusted_slot(e, adj);
            self.assign(id, rhs, e.span);
            return self.value(read_id(id, e.span), e.id, take);
        }
        let atomic = self.atomic(e).or_else(|| {
            matches!(e.kind, E::Field(..) | E::Index { .. } | E::Deref(_)).then(|| {
                let (p, span) = self.place(e);
                Operand(Read(p), span)
            })
        });
        let op = match atomic {
            Some(op) => {
                let op = self.value(op, e.id, take);
                if !snapshot || !matches!(op.0, Read(_) | Move(_)) {
                    return op;
                }
                let id = self.slot(e.id);
                self.assign(id, Use(op), e.span);
                read_id(id, e.span)
            }
            None => read_id(self.temp(e), e.span),
        };
        self.value(op, e.id, take)
    }

    fn needs_evaluation(&mut self, e: &Expr, call: bool) -> bool {
        self.types.adjustment(e.id).is_some()
            || match self.atomic(e) {
                Some(Operand(Read(p), _)) => {
                    // A call argument's last read through a view can end its loan before the next argument.
                    self.graph.locals[p.0 as usize].unset
                        || call && p.1.contains(&Projection::Deref)
                }
                Some(_) => false,
                None => true,
            }
    }

    fn operands<'e>(&mut self, xs: impl IntoIterator<Item = &'e Expr>, take: bool) -> Vec<Operand> {
        let xs: Vec<_> = xs.into_iter().collect();
        let last = xs.iter().rposition(|a| self.needs_evaluation(a, false));
        xs.into_iter()
            .enumerate()
            .map(|(i, a)| self.operand(a, last.is_some_and(|l| i < l), take))
            .collect()
    }

    fn freeze_prefixes(
        &mut self,
        place: &Place,
        origin: PrefixOrigin,
        span: TextRange,
    ) -> std::ops::Range<Id> {
        let first = self.graph.locals.len() as Id;
        for prefix in place.deref_prefixes() {
            let slot = self.alloc(Local {
                view: Some(Mode::Shared),
                scope: Some(ScopeRole::DerefPrefix(origin)),
                grade: Grade::Copy,
                ..Local::default()
            });
            self.assign(slot, Freeze(prefix), span);
        }
        first..self.graph.locals.len() as Id
    }

    fn call_args(
        &mut self,
        callee: Option<Id>,
        args: &[Expr],
        last: Option<usize>,
    ) -> Vec<Operand> {
        struct PendingBorrow {
            dst: Id,
            mode: Mode,
            place: Place,
            span: TextRange,
        }

        let mut pending = Vec::new();
        let mut locks = Vec::new();
        let mut operands = Vec::with_capacity(args.len());
        for (i, arg) in args.iter().enumerate() {
            let argument = callee.map(|id| (id, i as Id));
            let adjustment = self.types.adjustment(arg.id);
            // Evaluate index expressions and temporary bases at the argument's source position.
            let (place, dst) = match (&arg.kind, adjustment) {
                (E::Borrow(Mode::Mut, base), None | Some(Adjustment::Reborrow(_))) => {
                    let place = self.place(base).0;
                    let dst = self.slot(arg.id);
                    self.graph.locals[dst as usize].argument = argument;
                    (place, dst)
                }
                (
                    _,
                    Some(adj @ (Adjustment::Borrow(Mode::Mut) | Adjustment::Reborrow(Mode::Mut))),
                ) => {
                    let place = self.adjusted_place(arg, adj);
                    let dst = self.adjusted_slot(arg, adj);
                    self.graph.locals[dst as usize].argument = argument;
                    (place, dst)
                }
                (E::Borrow(Mode::Shared, _), None) => {
                    let id = self.slot(arg.id);
                    self.graph.locals[id as usize].argument = argument;
                    self.expr(arg, Some(id));
                    operands.push(self.value(read_id(id, arg.span), arg.id, true));
                    continue;
                }
                (
                    _,
                    Some(
                        adj @ (Adjustment::Borrow(Mode::Shared)
                        | Adjustment::Reborrow(Mode::Shared)),
                    ),
                ) => {
                    let place = self.adjusted_place(arg, adj);
                    let id = self.adjusted_slot(arg, adj);
                    self.graph.locals[id as usize].argument = argument;
                    self.assign(id, Borrow(Mode::Shared, place), arg.span);
                    operands.push(self.value(read_id(id, arg.span), arg.id, true));
                    continue;
                }
                _ => {
                    // Deferred borrows activate after the last argument has been evaluated.
                    let snapshot = (i + 1 < args.len() && last.is_some_and(|last| i <= last))
                        || !pending.is_empty();
                    operands.push(self.operand(arg, snapshot, true));
                    continue;
                }
            };
            if i + 1 < args.len() {
                locks.extend(
                    self.freeze_prefixes(&place, PrefixOrigin::PendingArgument, arg.span)
                        .map(|slot| (slot, arg.span)),
                );
            }
            let mut defer = |dst, mode, place| {
                pending.push(PendingBorrow {
                    dst,
                    mode,
                    place,
                    span: arg.span,
                });
                Place(dst, vec![])
            };
            let mut place = defer(dst, Mode::Mut, place);
            if let (E::Borrow(Mode::Mut, _), Some(adj @ Adjustment::Reborrow(mode))) =
                (&arg.kind, adjustment)
            {
                place.1.push(Projection::Deref);
                let reborrow = self.adjusted_slot(arg, adj);
                self.graph.locals[reborrow as usize].argument = argument;
                place = defer(reborrow, mode, place);
            }
            operands.push(self.value(Operand(Read(place), arg.span), arg.id, true));
        }
        for &(slot, span) in locks.iter().rev() {
            self.step(Drop(slot), span);
        }
        if !locks.is_empty() {
            let mut slots = locks.iter().map(|(slot, _)| slot).peekable();
            self.live.retain(|id| slots.next_if_eq(&id).is_none());
        }
        for borrow in pending {
            self.assign(borrow.dst, Borrow(borrow.mode, borrow.place), borrow.span);
        }
        operands
    }

    fn assign(&mut self, dst: Id, rhs: Rhs, span: TextRange) {
        self.step(
            Assign {
                dst: Place(dst, vec![]),
                rhs,
                grade: self.graph.locals[dst as usize].grade,
            },
            span,
        );
    }

    fn expr(&mut self, e: &Expr, dest: Option<Id>) {
        if self.current.is_none() {
            return;
        }
        let (span, mark) = (e.span, self.live.len());
        let mut end = span;
        let dst = dest.unwrap_or_else(|| self.slot(e.id));
        let rhs = match &e.kind {
            E::Block(stmts, tail) => {
                let (names, saved) = (self.names.len(), std::mem::take(&mut self.saved));
                for s in stmts {
                    self.stmt(s, saved);
                }
                self.optional(tail.as_deref(), dst, span);
                self.names.truncate(names);
                end = if saved {
                    TextRange::empty(span.end())
                } else {
                    last_char(span)
                };
                None
            }
            E::If(c, y, n) => {
                let [no, end] = [self.block(), self.block()];
                self.branch_on(no, span, |b| b.operand(c, false, false));
                self.expr(y, Some(dst));
                self.next(Goto(end), span, no);
                self.optional(n.as_deref(), dst, span);
                self.next(Goto(end), span, end);
                None
            }
            E::For(loop_) => {
                self.for_loop(e, loop_);
                Some(Use(Operand(Unit, span)))
            }
            E::Loop(body) => {
                let [head, end] = [self.block(), self.block()];
                self.next(Goto(head), span, head);
                self.loops.push((self.live.len(), head, end));
                self.expr(body, None);
                self.loops.pop();
                self.next(Goto(head), span, end);
                Some(Use(Operand(Unit, span)))
            }
            E::Continue | E::Break => {
                if let Some(&(depth, head, end)) = self.loops.last() {
                    self.drops(depth, span);
                    let to = if let E::Break = e.kind { end } else { head };
                    self.end(Goto(to), span);
                } else {
                    self.end(Fail(RuntimeKind::InvalidValue), span);
                }
                None
            }
            E::Return(v) => {
                self.ret(v.as_deref(), span, false);
                None
            }
            E::Binary(BinOp::Logic(op), x, y) => {
                self.expr(x, Some(dst));
                let [right, end] = [self.block(), self.block()];
                let (yes, no) = match op {
                    LogicOp::Or => (end, right),
                    LogicOp::And => (right, end),
                };
                self.next(If(read_id(dst, x.span), yes, no), span, right);
                self.expr(y, Some(dst));
                self.next(Goto(end), span, end);
                None
            }
            E::Binary(op, x, y) => {
                let mut ops = self.operands([&**x, &**y], !matches!(op, BinOp::Cmp(_)));
                Some(Binary(*op, ops.remove(0), ops.remove(0)))
            }
            E::Unary(op, x) => Some(Unary(*op, self.operand(x, false, true))),
            E::Borrow(mode, x) => {
                let (p, _) = self.place(x);
                Some(Borrow(*mode, p))
            }
            E::Deref(_) | E::Field(..) | E::Index { .. } if self.atomic(e).is_none() => {
                let (p, span) = self.place(e);
                Some(Use(self.value(Operand(Read(p), span), e.id, true)))
            }
            E::Repeat { element, len } => Some(Repeat {
                element: self.operand(element, false, true),
                len: *len,
            }),
            E::Make(shape, args) => {
                let mut fs = vec![Operand(Unit, span); args.len()];
                if args.iter().enumerate().any(|(i, (f, _))| i != *f) {
                    args.iter()
                        .for_each(|(f, a)| fs[*f] = self.operand(a, true, true));
                } else {
                    fs = self.operands(args.iter().map(|(_, a)| a), true);
                }
                Some(Make(shape.clone(), fs))
            }
            E::Method(_, args, _) => {
                let id = self.types.target(e.id).unwrap() as Id;
                let last = args.iter().rposition(|a| self.needs_evaluation(a, true));
                Some(Call(
                    Operand(Function(id), span),
                    self.call_args(Some(id), args, last),
                ))
            }
            E::App(_, args) if self.types.array_len(e.id).is_some() => {
                Some(Len(self.operand(&args[0], false, false)))
            }
            E::App(..) if self.types.panics(e.id) => {
                self.end(Fail(RuntimeKind::Panic), span);
                None
            }
            E::App(f, args) => {
                if let Some(take) = self.types.print_by_value(e.id) {
                    let arg = self.operand(&args[0], false, take);
                    Some(Print(arg))
                } else {
                    let last = args.iter().rposition(|a| self.needs_evaluation(a, true));
                    let snapshot =
                        last.is_some() || !args.is_empty() && self.needs_evaluation(f, true);
                    let f = self.operand(f, snapshot, true);
                    let callee = match f.0 {
                        Function(id) => Some(id),
                        _ => None,
                    };
                    Some(Call(f, self.call_args(callee, args, last)))
                }
            }
            E::Lam {
                params,
                captures,
                body,
            } => Some(self.lambda(e, params, captures, body)),
            E::Match(x, arms) => {
                self.match_arms(x, arms, dst, span);
                None
            }
            _ => match self.atomic(e) {
                Some(op) => Some(Use(self.value(op, e.id, true))),
                None => {
                    self.end(Fail(RuntimeKind::InvalidValue), span);
                    None
                }
            },
        };
        if let Some(rhs) = rhs {
            self.assign(dst, rhs, span);
        }
        self.leave(mark, end);
    }

    fn for_loop(&mut self, e: &Expr, loop_: &hir::ForLoop) {
        let hir::ForLoop {
            pat,
            element,
            source,
            end,
            body,
        } = loop_;
        let span = e.span;
        let names = self.names.len();
        let view = self
            .types
            .referents(source.id)
            .iter()
            .find(|r| r.path.is_empty())
            .map(|r| r.mode);
        let consume = end.is_none() && view.is_none();
        let state = if consume {
            let value = self.operand(source, false, true);
            let state = self.slot(source.id);
            self.assign(state, IntoIter(value), source.span);
            state
        } else {
            self.temp(source)
        };
        let ty = match self.types.type_at(source.id) {
            Some(T::Integer(t)) => *t,
            _ => infer::IntTy::Usize,
        };
        let number = |n| Operand(Int(Integer::from_bits(ty, n)), span);
        let index = if view.is_some() {
            let i = self.alloc(Local::default());
            self.assign(i, Use(number(0)), span);
            i
        } else {
            state
        };
        let bound = end.as_ref().map(|end| read_id(self.temp(end), end.span));
        if end.is_none() {
            self.graph.locals[state as usize].scope = Some(if consume {
                ScopeRole::Consume
            } else {
                ScopeRole::Borrow
            });
        }
        let item = self.slot(*element);
        let [head, enter, advance, done] = [self.block(), self.block(), self.block(), self.block()];
        self.next(Goto(head), span, head);
        if consume {
            self.next(
                Next {
                    len: self.types.array_len(e.id).unwrap(),
                    state,
                    item,
                    body: enter,
                    exhausted: done,
                },
                span,
                enter,
            );
        } else {
            let limit = bound.unwrap_or_else(|| number(self.types.array_len(e.id).unwrap() as u64));
            self.branch_on(done, span, |b| {
                let flag = b.alloc(Local::default());
                b.assign(
                    flag,
                    Binary(BinOp::Cmp(hir::CmpOp::Lt), read_id(index, span), limit),
                    span,
                );
                read_id(flag, span)
            });
            self.next(Goto(enter), span, enter);
            let rhs = match view {
                Some(mode) => Borrow(
                    mode,
                    Place(
                        state,
                        vec![
                            Projection::Deref,
                            Projection::Index {
                                register: Some(index),
                            },
                        ],
                    ),
                ),
                None => Use(read_id(index, span)),
            };
            self.assign(item, rhs, span);
        }
        let mark = self.live.len();
        self.loops.push((mark, advance, done));
        self.bind_value(pat, item, span, false);
        self.expr(body, None);
        self.loops.pop();
        let body_end = match body.kind {
            E::Block(..) => last_char(body.span),
            _ => span,
        };
        self.leave(mark, body_end);
        self.names.truncate(names);
        self.next(Goto(advance), span, advance);
        if !consume {
            self.assign(
                index,
                Binary(
                    BinOp::Arith(hir::ArithOp::Add),
                    read_id(index, span),
                    number(1),
                ),
                span,
            );
        }
        self.next(Goto(head), span, done);
    }

    fn lambda(&mut self, e: &Expr, ps: &Params<Option<hir::Type>>, cs: &[String], b: &Expr) -> Rhs {
        let mut locals = param_locals(self.types, ps);
        let ids = cs
            .iter()
            .map(|n| {
                let &(Bound(source, _), ref p) = self.resolve(n).expect("checked capture");
                let id = if p.1.is_empty() {
                    p.0
                } else {
                    let (p, id) = (p.clone(), self.slot(source));
                    self.assign(id, Use(Operand(Read(p), e.span)), e.span);
                    id
                };
                let unset = self.graph.locals[id as usize].unset;
                locals.push(local(self.types, Some(n), source, unset, false));
                id
            })
            .collect();
        Closure(Box::new(build(self.types, locals, b, false, e.span)), ids)
    }

    fn optional(&mut self, e: Option<&Expr>, dst: Id, span: TextRange) {
        match e {
            Some(e) => self.expr(e, Some(dst)),
            None => self.assign(dst, Use(Operand(Unit, span)), span),
        }
    }

    fn ret(&mut self, v: Option<&Expr>, span: TextRange, saved: bool) {
        self.optional(v, self.graph.result, span);
        if saved && self.graph.locals[self.graph.result as usize].grade == Grade::Linear {
            self.step(CheckDrop(self.graph.result), v.unwrap().span);
        }
        self.drops(0, span);
        let src = v.map_or(span, |e| e.span);
        self.end(Return(read_id(self.graph.result, src)), span);
    }

    fn branch_on(&mut self, no: BlockId, s: TextRange, f: impl FnOnce(&mut Self) -> Operand) {
        let m = self.live.len();
        let (cond, yes) = (f(self), self.block());
        if self.live.len() == m {
            return self.next(If(cond, yes, no), s, yes);
        }
        let [y, n] = [self.block(), self.block()];
        self.end(If(cond, y, n), s);
        for (from, to) in [(y, yes), (n, no)] {
            self.current = Some(from);
            self.drops(m, s);
            #[cfg(debug_assertions)]
            self.step(Scope(self.live[..m].last().map_or(0, |&id| id + 1)), s);
            self.end(Goto(to), s);
        }
        self.live.truncate(m);
        self.current = Some(yes);
    }

    fn guard_loan(&mut self, subject: Place, span: TextRange) {
        let slot = self.alloc(Local {
            view: Some(Mode::Shared),
            closure: true,
            scope: Some(ScopeRole::GuardSubject),
            grade: Grade::Copy,
            ..Local::default()
        });
        self.assign(slot, Borrow(Mode::Shared, subject), span);
    }

    fn match_arms(&mut self, x: &Expr, arms: &[Arm], dst: Id, span: TextRange) {
        if arms.is_empty() {
            self.temp(x);
            return self.end(Fail(RuntimeKind::InvalidValue), span);
        }
        let place_subject = is_place(self.types, x);
        let (src, source) = if place_subject {
            self.place(x)
        } else {
            (Place(self.temp(x), vec![]), x.span)
        };
        let (input, end) = (Operand(Read(src.clone()), source), self.block());
        for Arm(p, guard, body) in arms {
            let (names, miss) = (self.names.len(), self.block());
            self.branch_on(miss, span, |b| {
                let flag = b.alloc(Local::default());
                b.assign(flag, Matches(input.clone(), p.clone()), span);
                read_id(flag, span)
            });
            if let Some(g) = guard {
                projections(p, &src, &mut self.graph.field_names, &mut self.names);
                self.branch_on(miss, g.span, |b| {
                    b.freeze_prefixes(&src, PrefixOrigin::Guard, x.span);
                    b.guard_loan(src.clone(), x.span);
                    b.operand(g, false, false)
                });
                self.names.truncate(names);
            }
            let arm_mark = self.live.len();
            if place_subject
                && self.types.grade(x.id) == Grade::Linear
                && matches!(p, Pattern::Product(..))
                && !has_discard(p)
            {
                let tmp = self.slot(x.id);
                let op = self.value(input.clone(), x.id, true);
                self.assign(tmp, Use(op), source);
                self.bind_value(p, tmp, source, false);
            } else if place_subject {
                let mut bindings = vec![];
                projections(p, &src, &mut self.graph.field_names, &mut bindings);
                for (name, place) in bindings {
                    let id = self.alloc(local(self.types, Some(&name), name.0, false, false));
                    let op = self.value(Operand(Read(place), source), name.0, true);
                    self.assign(id, Use(op), source);
                }
            } else {
                self.bind_value(p, src.0, source, false);
            }
            self.expr(body, Some(dst));
            self.leave(arm_mark, span);
            self.names.truncate(names);
            self.next(Goto(end), span, miss);
        }
        self.next(Fail(RuntimeKind::InvalidValue), span, end);
    }

    fn bind_value(&mut self, pat: &Pattern, root: Id, span: TextRange, saved: bool) {
        let mut fields = vec![];
        walk_pattern(pat, &mut Vec::new(), None, &mut |pat, path, _| match pat {
            Pattern::Any(Some(n)) => {
                let binding = self.alloc(local(self.types, Some(n), n.0, false, saved));
                fields.push(Transfer {
                    path: path.to_vec(),
                    binding,
                });
            }
            Pattern::Discard(id, site) if self.types.grade(*id) == Grade::Linear => {
                self.step(DiscardLinear(root), *site)
            }
            _ => {}
        });
        self.step(Unpack { root, fields }, span);
    }

    // Applies a compound assignment's operator to the place's current value and `e`, as the
    // binary expression `p op e` spanning the statement would.
    fn compound(
        &mut self,
        place: ExprId,
        mut current: Operand,
        op: ArithOp,
        e: &Expr,
        span: TextRange,
    ) -> Operand {
        let sum = self.slot(place);
        let mark = self.live.len();
        // Read the place before evaluating an operand that could write it.
        if self.needs_evaluation(e, false) {
            let id = self.slot(place);
            let at = current.1;
            self.assign(id, Use(current), at);
            current = read_id(id, at);
        }
        let value = self.operand(e, false, true);
        self.assign(sum, Binary(BinOp::Arith(op), current, value), span);
        self.leave(mark, span);
        read_id(sum, span)
    }

    fn stmt(&mut self, s: &Stmt, saved: bool) {
        let first = self.names.len();
        let span = match s {
            Stmt::Bind(n, binding, e) => {
                let id = self.alloc(local(self.types, None, n.0, false, saved));
                self.expr(e, Some(id));
                let local = &mut self.graph.locals[id as usize];
                local.name = Some(n.1.clone());
                local.hidden = *binding == hir::Binding::Hidden;
                self.names.push((n.clone(), Place(id, vec![])));
                e.span
            }
            Stmt::Declare(n, _) => {
                let id = self.alloc(local(self.types, Some(n), n.0, true, saved));
                self.assign(id, Uninit, TextRange::default());
                self.graph.entry_span
            }
            Stmt::Destructure(p, span, binding, e) => {
                let (pos, src) = (self.live.len(), self.temp(e));
                let bound = self.graph.locals.len();
                self.bind_value(p, src, *span, saved);
                for local in &mut self.graph.locals[bound..] {
                    local.hidden = *binding == hir::Binding::Hidden;
                }
                self.step(Drop(src), *span);
                self.live.remove(pos);
                *span
            }
            Stmt::Store(v, op, e) => {
                let mark = self.live.len();
                let (p, span) = self.place(v);
                let input = match op {
                    Some((op, at)) => {
                        self.compound(v.id, Operand(Read(p.clone()), span), *op, e, *at)
                    }
                    None => self.operand(e, false, true),
                };
                self.step(
                    Assign {
                        dst: p,
                        rhs: Use(input),
                        grade: self.types.grade(v.id),
                    },
                    v.span,
                );
                self.leave(mark, v.span);
                return;
            }
            Stmt::Expr(e) => return self.expr(e, None),
        };
        if saved {
            // Unpack establishes all linear obligations before a later binding can hide one.
            for i in first..self.names.len() {
                let name = &self.names[i].0;
                if let Some((_, prev)) = self.names[..i].iter().rev().find(|(n, _)| n.1 == name.1) {
                    self.step(CheckDrop(prev.0), span);
                }
            }
        }
    }
}

fn is_place(types: &Checked, e: &Expr) -> bool {
    match &e.kind {
        E::Var(_) | E::Deref(_) => true,
        E::Field(base, _) | E::Index { base, .. } => {
            types.adjustment(base.id) == Some(Adjustment::Deref) || is_place(types, base)
        }
        _ => false,
    }
}

fn has_discard(p: &Pattern) -> bool {
    match p {
        Pattern::Discard(..) => true,
        Pattern::Product(_, fields, _) => fields.iter().any(has_discard),
        _ => false,
    }
}

fn walk_pattern(
    pat: &Pattern,
    path: &mut Vec<usize>,
    label: Option<&str>,
    visit: &mut impl FnMut(&Pattern, &[usize], Option<&str>),
) {
    visit(pat, path, label);
    if let Pattern::Product(shape, fields, _) = pat {
        for (i, field) in fields.iter().enumerate() {
            let label = match shape {
                hir::Shape::Record(_, labels) => Some(labels[i].as_str()),
                _ => None,
            };
            path.push(i);
            walk_pattern(field, path, label, visit);
            path.pop();
        }
    }
}

fn projections(
    p: &Pattern,
    src: &Place,
    field_names: &mut BTreeMap<Place, String>,
    out: &mut Vec<(Binding, Place)>,
) {
    walk_pattern(p, &mut Vec::new(), None, &mut |pat, path, label| {
        let mut field = src.clone();
        field.1.extend(path.iter().copied().map(Projection::Field));
        if let Some(label) = label {
            field_names
                .entry(field.clone())
                .or_insert_with(|| label.to_owned());
        }
        if let Pattern::Any(Some(name)) = pat {
            out.push((name.clone(), field));
        }
    });
}

fn param_locals<T>(types: &Checked, ps: &Params<T>) -> Vec<Local> {
    ps.iter()
        .enumerate()
        .map(|(i, (n, _))| local(types, Some(n), ExprId(ps.0 .0 + i), false, false))
        .collect()
}

/// Lowers one checked function with its parameters in calling-convention order.
/// Debug builds verify the graph and panic on a violation.
pub(crate) fn function(types: &Checked, f: &hir::Function) -> Graph {
    #[cfg(debug_assertions)]
    types.verify_cfg_inputs(&f.body);
    let ps = param_locals(types, &f.params);
    build(types, ps, &f.body, false, f.name_span)
}

/// Lowers a submission with its persistent locals kept across calls.
/// Debug builds verify the graph and panic on a violation.
pub(crate) fn chunk(types: &Checked, e: &Expr, locals: Vec<Local>) -> Graph {
    #[cfg(debug_assertions)]
    types.verify_cfg_inputs(e);
    build(types, locals, e, true, e.span)
}

#[cfg(debug_assertions)]
impl Graph {
    /// Requires every block to have an exit. In blocks reachable from entry:
    /// - Incoming live sets must agree at joins.
    /// - Each local may have at most one `Live`; saved locals and the result have none.
    /// - Reads, writes and captures require a live local, a saved local or the result.
    /// - Only live locals may be dropped, and all live IDs must be below each scope bound.
    /// - Unpack destinations are distinct and their source paths are disjoint.
    /// - Next transfers one element from the iterator. DropRest only cleans up iterators.
    /// - A return requires an empty live set.
    fn verify(&self) {
        use std::collections::BTreeSet;
        for (i, block) in self.blocks.iter().enumerate() {
            assert!(block.exit.is_some(), "missing exit in block {i}");
        }
        let mut defined = vec![false; self.locals.len()];
        let mut entries = vec![None; self.blocks.len()];
        let mut pending = vec![(0, BTreeSet::new())];
        while let Some((i, mut live)) = pending.pop() {
            if let Some(prev) = &entries[i] {
                assert_eq!(
                    prev, &live,
                    "live sets differ at join into block {i}: {prev:?} vs {live:?}"
                );
                continue;
            }
            entries[i] = Some(live.clone());
            let b = &self.blocks[i];
            let check = |id: Id, live: &BTreeSet<Id>| {
                assert!(
                    self.locals[id as usize].saved || id == self.result || live.contains(&id),
                    "local {id} used without Live in block {i}"
                );
            };
            let check_place = |p: &Place, live: &BTreeSet<Id>| {
                check(p.0, live);
                for proj in &p.1 {
                    if let Projection::Index { register } = proj {
                        check(register.expect("wildcard index in CFG"), live);
                    }
                }
            };
            let read = |v: &Operand, live: &BTreeSet<Id>| {
                if let Read(p) | Move(p) = &v.0 {
                    check_place(p, live);
                }
            };
            for (step, _) in &b.steps {
                match step {
                    Unpack { root, fields } => {
                        check(*root, &live);
                        let mut paths = BTreeSet::new();
                        let mut destinations = BTreeSet::from([*root]);
                        for f in fields {
                            check(f.binding, &live);
                            assert!(destinations.insert(f.binding));
                            assert!(paths.insert(&f.path));
                        }
                        let paths: Vec<_> = paths.into_iter().collect();
                        assert!(paths.windows(2).all(|pair| !pair[1].starts_with(pair[0])));
                    }
                    DiscardLinear(id) => check(*id, &live),
                    CheckDrop(id) => check(*id, &live),
                    Scope(first) => assert!(
                        live.last().is_none_or(|&id| id < *first),
                        "local IDs must be below {first} after Scope in block {i}: {live:?}"
                    ),
                    Live(id) => {
                        let k = *id as usize;
                        assert!(
                            !self.locals[k].saved && *id != self.result,
                            "unexpected Live for saved or result local {id} in block {i}"
                        );
                        assert!(
                            !std::mem::replace(&mut defined[k], true) && live.insert(*id),
                            "duplicate Live for local {id} in block {i}"
                        );
                    }
                    DropRest(id) | Drop(id) => {
                        assert_eq!(
                            matches!(step, DropRest(_)),
                            self.locals[*id as usize].scope == Some(ScopeRole::Consume)
                        );
                        assert!(
                            live.remove(id),
                            "local {id} dropped while not live in block {i}"
                        );
                    }
                    Assign { dst: p, rhs, .. } => {
                        check_place(p, &live);
                        assert_eq!(
                            matches!(rhs, IntoIter(_)),
                            self.locals[p.0 as usize].scope == Some(ScopeRole::Consume)
                        );
                        assert_eq!(
                            matches!(rhs, Freeze(_)),
                            matches!(
                                self.locals[p.0 as usize].scope,
                                Some(ScopeRole::DerefPrefix(_))
                            )
                        );
                        if let Use(Operand(Read(field), _)) = rhs {
                            assert!(
                                field.1.is_empty()
                                    || !p.1.is_empty()
                                    || self.locals[p.0 as usize].grade == Grade::Copy
                                    || self.locals[p.0 as usize].name.is_none(),
                                "non-Copy field copied into a binding while its root still owns it"
                            );
                        }
                        for v in rhs.operands() {
                            read(v, &live);
                        }
                        match rhs {
                            Closure(_, ids) => ids.iter().for_each(|&id| check(id, &live)),
                            Borrow(_, p) | Freeze(p) => check_place(p, &live),
                            _ => {}
                        }
                    }
                }
            }
            match &b.exit.as_ref().unwrap().0 {
                Next {
                    state,
                    item,
                    body,
                    exhausted,
                    ..
                } => {
                    assert_eq!(self.locals[*state as usize].scope, Some(ScopeRole::Consume));
                    assert_ne!(state, item);
                    assert_eq!(
                        self.locals[*state as usize].grade,
                        self.locals[*item as usize].grade
                    );
                    for id in [state, item] {
                        check(*id, &live);
                    }
                    pending.extend([(*body, live.clone()), (*exhausted, live)]);
                }
                Goto(y) => pending.push((*y, live)),
                If(v, y, n) => {
                    read(v, &live);
                    pending.extend([(*y, live.clone()), (*n, live)]);
                }
                Return(v) => {
                    read(v, &live);
                    assert!(
                        live.is_empty(),
                        "missing Drop on return in block {i}: {live:?}"
                    );
                }
                Fail(_) => {}
            }
        }
    }
}

#[cfg(all(test, debug_assertions))]
#[test]
#[should_panic(expected = "missing Drop on return")]
fn rejects_live_local_at_return() {
    let s = TextRange::default();
    let block = |steps, exit| Block {
        steps,
        exit: Some((exit, s)),
    };
    Graph {
        locals: vec![Local::default(); 3],
        field_names: BTreeMap::default(),
        result: 2,
        entry_span: s,
        blocks: vec![
            block(vec![(Live(0), s), (Live(1), s)], Goto(1)),
            block(vec![(Drop(0), s)], Return(Operand(Unit, s))),
        ],
    }
    .verify();
}

#[cfg(test)]
#[test]
fn nested_field_reads_keep_the_parameter_as_their_root() {
    let p =
        crate::check("fn f(p: ((i32, i32), i32)) -> (i32, i32) { a = p.0.0; (a, p.0.1) }").unwrap();
    let g = function(&p.types, &p.module.functions[0]);
    let mut assigns = g.blocks[0].steps.iter().filter_map(|(s, _)| match s {
        Assign { dst, rhs, .. } => Some((dst, rhs)),
        _ => None,
    });
    let Some((a, Use(Operand(Read(first), _)))) = assigns.next() else {
        panic!("expected a field read");
    };
    assert_eq!(
        (first.0, first.1.as_slice()),
        (0, &[Projection::Field(0), Projection::Field(0)][..])
    );
    let Some((_, Make(_, args))) = assigns.next() else {
        panic!("expected both tuple operands in place");
    };
    assert!(matches!(&args[0].0, Read(p) if p.0 == a.0 && p.1.is_empty()));
    assert!(
        matches!(&args[1].0, Read(p) if p.0 == 0 && p.1 == [Projection::Field(0), Projection::Field(1)])
    );
}

#[cfg(test)]
#[test]
fn local_grades_follow_bindings_through_destructuring_and_shadowing() {
    let p = crate::check(
        "copy enum E<a> { V(a) }
        fn f(p: (E<bool>, Box<bool>)) { (x, y) = p; mut x: bool; id = z -> z }",
    )
    .unwrap();
    let g = function(&p.types, &p.module.functions[0]);
    let named: Vec<_> = g
        .locals
        .iter()
        .filter_map(|l| {
            Some((
                l.name.as_deref()?,
                l.grade == Grade::Copy,
                p.types.type_at(l.type_id?).is_some(),
            ))
        })
        .collect();
    assert_eq!(
        named,
        [
            ("p", false, true),
            ("x", true, true),
            ("y", false, true),
            ("x", true, true),
            ("id", true, false),
        ]
    );
}

#[cfg(test)]
#[test]
fn linear_grades_reach_locals() {
    let p = crate::check(
        "linear struct Tx { id: u32 }
         copy struct Wrap<a> { v: a }
         fn f(p: for<a> (a -> a, Tx), w: Wrap<Box<Tx>>, a: for<a> (a, bool)) {
             (_, Tx { id: n }) = p; print(n); Wrap { v } = w; Tx { id } = unbox(v); print(id)
         }",
    )
    .unwrap();
    let g = function(&p.types, &p.module.functions[0]);
    let grades: Vec<_> = g
        .locals
        .iter()
        .filter_map(|l| Some((l.name.as_deref()?, l.grade)))
        .collect();
    assert_eq!(
        grades,
        [
            ("p", Grade::Linear),
            ("w", Grade::Linear),
            ("a", Grade::Affine),
            ("n", Grade::Copy),
            ("v", Grade::Linear),
            ("id", Grade::Copy)
        ]
    );
}

#[cfg(test)]
#[test]
fn borrow_paths_and_partially_inferred_view_slots() {
    let p = crate::check(
        "fn project(t: &mut (&mut i32,)) -> &mut i32 { &mut *(t.0) }
                          fn f() { h = x -> { pair = (true, &x); print(pair) } }",
    )
    .unwrap();
    let graph = function(&p.types, &p.module.functions[0]);
    assert!(graph.blocks[0].steps.iter().any(|(step,_)| matches!(step,
        Assign { rhs: Borrow(Mode::Mut, Place(0,path)), .. } if path == &[Projection::Deref, Projection::Field(0), Projection::Deref])));
    let graph = function(&p.types, &p.module.functions[1]);
    let lambda = graph.blocks[0]
        .steps
        .iter()
        .find_map(|(s, _)| match s {
            Assign {
                rhs: Closure(g, _), ..
            } => Some(g),
            _ => None,
        })
        .unwrap();
    let pair = lambda
        .locals
        .iter()
        .find(|l| l.name.as_deref() == Some("pair"))
        .unwrap()
        .type_id
        .unwrap();
    assert!(p.types.type_at(pair).is_none());
    let [referent] = p.types.referents(pair) else {
        panic!("expected one view slot")
    };
    assert_eq!(referent.path, [Some(1)]);
    assert_eq!(referent.mode, Mode::Shared);
}
