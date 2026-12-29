//! Lowers checked expressions to basic blocks with explicit storage lifetimes.
//!
//! Both [`crate::ownership`] and [`crate::eval`] consume this graph. Deciding `Read` versus
//! `Move`, explicit `Drop` edges, and `CheckDrop` barriers here keeps runtime execution free of
//! ownership bookkeeping beyond clearing moved whole-local registers.
use crate::RuntimeKind;
use infer::hir::{
    self, Arm, BinOp, Bound, Builtin, Expr, ExprId, ExprKind as E, LogicOp, Params, Pattern,
    Place::Var, Stmt,
};
use infer::{integer::Integer, Checked, Grade, InferredType as T};
use syntax::TextRange;
use {Action::*, Exit::*, Input::*, Rhs::*};

pub(crate) type Id = u32;
type BlockId = usize;
type Binding = Bound<String>;

#[derive(Debug, Clone, Default)]
pub(crate) struct Local {
    /// The binding name, or `None` for a temporary.
    pub name: Option<String>,
    /// May hold a non-scalar value, so dropping the local must clear its register.
    pub closure: bool,
    /// Ownership grade after inference.
    pub grade: Grade,
    /// Key for the type in Checked, also retained by saved REPL bindings.
    pub type_id: Option<ExprId>,
    /// Declared without a value (`mut x: T`), so reads check initialization at runtime.
    pub unset: bool,
    /// Persists across REPL submissions and receives neither `Live` nor `Drop`.
    pub saved: bool,
}

pub(crate) fn local(t: &Checked, n: Option<&str>, s: ExprId, unset: bool, saved: bool) -> Local {
    Local {
        name: n.map(Into::into),
        closure: closure(t.type_at(s)),
        grade: t.grade(s),
        type_id: Some(s),
        unset,
        saved,
    }
}

/// A local followed by a path of field indices.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Place(pub Id, pub Vec<usize>);

impl Place {
    pub fn contains(&self, other: &Self) -> bool {
        self.0 == other.0 && other.1.starts_with(&self.1)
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
    /// Takes the value of an operand.
    Use(Operand),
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
    Assign(Place, Rhs),
    /// Ends a local's lifetime. An uninitialized local has no value to release.
    Drop(Id),
    GuardViolation,
    /// Statically rejects a live linear local on `_` discard, projected field overwrite, REPL
    /// shadowing, or an unconsumed REPL tail without clearing registers captured by closures.
    CheckDrop(Id),
}

#[derive(Debug)]
pub(crate) enum Exit {
    /// Jumps to the target block.
    Goto(BlockId),
    /// Jumps to the first target if the operand is true, or the second if false.
    If(Operand, BlockId, BlockId),
    /// Returns the operand to the caller.
    Return(Operand),
    /// Stops evaluation with the given runtime error.
    Fail(RuntimeKind),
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
    pub result: Id,
    pub entry_span: TextRange,
}

struct Builder<'a> {
    types: &'a Checked,
    saved: bool,
    graph: Graph,
    current: Option<BlockId>,
    live: Vec<Id>,
    names: Vec<(Binding, Place)>,
    guards: Vec<Place>,
    loops: Vec<(usize, BlockId, BlockId)>,
}

fn strip(mut e: &Expr) -> &Expr {
    while let E::Ann(x, _) = &e.kind {
        e = x;
    }
    e
}

fn closure(ty: Option<&T>) -> bool {
    !matches!(ty, Some(T::Integer(_) | T::Bool | T::Unit))
}

/// Builds a graph. Debug builds verify it and panic on a violation.
fn build(t: &Checked, locals: Vec<Local>, body: &Expr, saved: bool, entry: TextRange) -> Graph {
    let mut b = Builder {
        types: t,
        saved,
        current: Some(0),
        graph: Graph::default(),
        live: vec![],
        names: vec![],
        guards: vec![],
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
    b.ret(Some(body), TextRange::empty(body.span.end()), saved);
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
            self.step(Drop(self.live[i]), span);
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

    fn atomic(&self, e: &Expr) -> Option<Operand> {
        let inner = strip(e);
        let v = match &inner.kind {
            E::Integer { .. } => Int(self.types.literal(inner.id)?),
            E::Bool(v) => Bool(*v),
            E::Unit => Unit,
            E::Var(_) if self.types.target(inner.id).is_some() => {
                Function(self.types.target(inner.id).unwrap() as Id)
            }
            E::Var(n) => self
                .resolve(n)
                .map(|(_, p)| Read(p.clone()))
                .or(Builtin::named(n).map(Builtin))?,
            E::Field(x, _) => {
                if let Operand(Read(mut p), base) = self.atomic(x)? {
                    let s = match (self.graph.locals[p.0 as usize].unset, &strip(x).kind) {
                        (false, _) => inner.span,
                        (true, E::Var(_)) => x.span,
                        _ => base,
                    };
                    p.1.extend(self.types.path(inner.id));
                    return Some(Operand(Read(p), s));
                }
                return None;
            }
            _ => return None,
        };
        Some(Operand(v, inner.span))
    }

    fn value(&mut self, mut op: Operand, src: ExprId, take: bool) -> Operand {
        if let (true, Read(p)) = (take, &op.0) {
            if !(p.1.is_empty() && self.graph.locals[p.0 as usize].grade == Grade::Copy
                || !p.1.is_empty() && self.types.is_copy(src))
            {
                if self.guards.iter().any(|g| g.contains(p) || p.contains(g)) {
                    self.step(GuardViolation, op.1);
                }
                op.0 = Move(p.clone());
            }
        }
        op
    }

    fn operand(&mut self, e: &Expr, snapshot: bool, take: bool) -> Operand {
        let op = match self.atomic(e) {
            Some(op) => {
                let op = self.value(op, strip(e).id, take);
                if !snapshot || !matches!(op.0, Read(_) | Move(_)) {
                    return op;
                }
                let id = self.slot(e.id);
                self.assign(id, Use(op), e.span);
                read_id(id, e.span)
            }
            None => read_id(self.temp(e), strip(e).span),
        };
        self.value(op, e.id, take)
    }

    fn operands<'e>(&mut self, xs: impl IntoIterator<Item = &'e Expr>, take: bool) -> Vec<Operand> {
        let xs: Vec<_> = xs.into_iter().collect();
        let last = xs.iter().rposition(|a| {
            !self
                .atomic(a)
                .is_some_and(|v| !matches!(v.0, Read(p) if self.graph.locals[p.0 as usize].unset))
        });
        xs.into_iter()
            .enumerate()
            .map(|(i, a)| self.operand(a, last.is_some_and(|l| i < l), take))
            .collect()
    }

    fn assign(&mut self, dst: Id, rhs: Rhs, span: TextRange) {
        self.step(Assign(Place(dst, vec![]), rhs), span);
    }

    fn expr(&mut self, e: &Expr, dest: Option<Id>) {
        if self.current.is_none() {
            return;
        }
        let e = strip(e);
        let (span, mark) = (e.span, self.live.len());
        let dst = dest.unwrap_or_else(|| self.slot(e.id));
        let rhs = match &e.kind {
            E::Block(stmts, tail) => {
                let (names, saved) = (self.names.len(), std::mem::take(&mut self.saved));
                for s in stmts {
                    self.stmt(s, saved);
                }
                self.optional(tail.as_deref(), dst, span);
                self.names.truncate(names);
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
                self.next(If(read_id(dst, strip(x).span), yes, no), span, right);
                self.expr(y, Some(dst));
                self.next(Goto(end), span, end);
                None
            }
            E::Binary(op, x, y) => {
                let mut ops = self.operands([&**x, &**y], !matches!(op, BinOp::Cmp(_)));
                Some(Binary(*op, ops.remove(0), ops.remove(0)))
            }
            E::Unary(op, x) => Some(Unary(*op, self.operand(x, false, true))),
            E::Field(x, _) if self.atomic(e).is_none() => {
                let p = Place(self.temp(x), self.types.path(e.id).to_vec());
                Some(Use(self.value(Operand(Read(p), e.span), e.id, true)))
            }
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
                let f = Function(self.types.target(e.id).unwrap() as Id);
                Some(Call(Operand(f, span), self.operands(args, true)))
            }
            E::App(f, args) => {
                let take = !matches!(self.atomic(f), Some(Operand(Builtin(Builtin::Print), _)));
                let mut ops = self.operands(std::iter::once(&**f).chain(args), take);
                Some(Call(ops.remove(0), ops))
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
            _ if self.atomic(e).is_some() => {
                Some(Use(self.value(self.atomic(e).unwrap(), e.id, true)))
            }
            _ => {
                self.end(Fail(RuntimeKind::InvalidValue), span);
                None
            }
        };
        if let Some(rhs) = rhs {
            self.assign(dst, rhs, span);
        }
        let mut end = span;
        if matches!(e.kind, E::Block(..)) {
            end = TextRange::empty(span.end());
        }
        self.leave(mark, end);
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
        let src = v.map_or(span, |e| strip(e).span);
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

    fn match_arms(&mut self, x: &Expr, arms: &[Arm], dst: Id, span: TextRange) {
        if arms.is_empty() {
            self.temp(x);
            return self.end(Fail(RuntimeKind::InvalidValue), span);
        }
        let (src, source) = match self.atomic(x) {
            Some(Operand(Read(p), s)) => (p, s),
            _ => (Place(self.temp(x), vec![]), strip(x).span),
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
                projections(p, &src, self.types, &mut self.names);
                self.guards.push(src.clone());
                self.branch_on(miss, g.span, |b| b.operand(g, false, false));
                self.guards.pop();
                self.names.truncate(names);
            }
            let arm_mark = self.live.len();
            self.bind_pat(p, &src, source, false, x.id);
            self.expr(body, Some(dst));
            self.leave(arm_mark, span);
            self.names.truncate(names);
            self.next(Goto(end), span, miss);
        }
        self.next(Fail(RuntimeKind::InvalidValue), span, end);
    }

    fn check_shadow(&mut self, name: &str, saved: bool, span: TextRange) {
        if let (true, Some((_, prev))) = (saved, self.resolve(name)) {
            self.step(CheckDrop(prev.0), span);
        }
    }

    fn bind_pat(&mut self, pat: &Pattern, root: &Place, sp: TextRange, sv: bool, src_id: ExprId) {
        let mut bs = vec![];
        if let Some(site) = projections(pat, root, self.types, &mut bs) {
            self.step(CheckDrop(root.0), site);
        }
        // Destructuring a linear product reads each field first (avoiding partial-move rejection)
        // and then consumes the whole root by moving it into a short-lived `Affine` slot.
        let unpack =
            self.types.grade(src_id) == Grade::Linear && matches!(pat, Pattern::Product(..));
        for (n, p) in bs {
            self.check_shadow(&n, sv, sp);
            let id = self.alloc(local(self.types, Some(&n), n.0, false, sv));
            let op = self.value(Operand(Read(p), sp), n.0, !unpack);
            self.assign(id, Use(op), sp);
        }
        if unpack {
            let (m, id) = (self.live.len(), self.slot(src_id));
            self.graph.locals[id as usize].grade = Grade::Affine;
            let op = self.value(Operand(Read(root.clone()), sp), src_id, true);
            self.assign(id, Use(op), sp);
            self.leave(m, sp);
        }
    }

    fn stmt(&mut self, s: &Stmt, saved: bool) {
        match s {
            Stmt::Bind(n, _, e) => {
                let id = self.alloc(local(self.types, None, n.0, false, saved));
                self.expr(e, Some(id));
                self.check_shadow(n, saved, e.span);
                self.graph.locals[id as usize].name = Some(n.1.clone());
                self.names.push((n.clone(), Place(id, vec![])));
            }
            Stmt::Declare(n, _) => {
                self.check_shadow(n, saved, self.graph.entry_span);
                let id = self.alloc(local(self.types, Some(n), n.0, true, saved));
                self.assign(id, Uninit, TextRange::default());
            }
            Stmt::Destructure(p, span, e) => {
                let (pos, src) = (self.live.len(), self.temp(e));
                self.bind_pat(p, &Place(src, vec![]), *span, saved, e.id);
                self.step(Drop(src), *span);
                self.live.remove(pos);
            }
            Stmt::Store(v, e) => {
                let Var {
                    name,
                    span,
                    id,
                    fields,
                } = v;
                let (mark, input) = (self.live.len(), self.operand(e, false, true));
                let mut p = self.resolve(name).expect("checked assignment").1.clone();
                if !fields.is_empty() {
                    p.1.extend(self.types.path(*id));
                }
                if self.guards.iter().any(|g| g.0 == p.0) {
                    self.step(GuardViolation, *span);
                }
                let root = p.0;
                self.step(Assign(p, Use(input)), *span);
                // Checked after `Assign` so an uninitialized or moved root reports that error first.
                if !fields.is_empty() && self.types.grade(*id) == Grade::Linear {
                    self.step(CheckDrop(root), *span);
                }
                self.leave(mark, *span);
            }
            Stmt::Expr(e) => self.expr(e, None),
        }
    }
}

fn projections(
    p: &Pattern,
    src: &Place,
    types: &Checked,
    out: &mut Vec<(Binding, Place)>,
) -> Option<TextRange> {
    match p {
        Pattern::Discard(id, sp) if types.grade(*id) == Grade::Linear => Some(*sp),
        Pattern::Any(Some(n)) => {
            out.push((n.clone(), src.clone()));
            None
        }
        Pattern::Product(_, ps) => ps.iter().enumerate().fold(None, |hit, (i, p)| {
            let mut field = src.clone();
            field.1.push(i);
            hit.or(projections(p, &field, types, out))
        }),
        _ => None,
    }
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
    let ps = param_locals(types, &f.params);
    build(types, ps, &f.body, false, f.name_span)
}

/// Lowers a submission with its persistent locals kept across calls.
/// Debug builds verify the graph and panic on a violation.
pub(crate) fn chunk(types: &Checked, e: &Expr, locals: Vec<Local>) -> Graph {
    build(types, locals, e, true, e.span)
}

#[cfg(debug_assertions)]
impl Graph {
    /// Requires every block to have an exit. In blocks reachable from entry:
    /// - Incoming live sets must agree at joins.
    /// - Each local may have at most one `Live`; saved locals and the result have none.
    /// - Reads, writes and captures require a live local, a saved local or the result.
    /// - Only live locals may be dropped, and all live IDs must be below each scope bound.
    /// - Dropping a moved local releases nothing.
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
            let read = |v: &Operand, live: &BTreeSet<Id>| {
                if let Read(p) | Move(p) = &v.0 {
                    check(p.0, live);
                }
            };
            for (step, _) in &b.steps {
                match step {
                    GuardViolation => {}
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
                    Drop(id) => assert!(
                        live.remove(id),
                        "local {id} dropped while not live in block {i}"
                    ),
                    Assign(p, rhs) => {
                        check(p.0, &live);
                        match rhs {
                            Use(v) | Unary(_, v) | Matches(v, _) => read(v, &live),
                            Binary(_, a, b) => [a, b].into_iter().for_each(|v| read(v, &live)),
                            Make(_, xs) => xs.iter().for_each(|v| read(v, &live)),
                            Call(f, xs) => {
                                std::iter::once(f).chain(xs).for_each(|v| read(v, &live))
                            }
                            Closure(_, ids) => ids.iter().for_each(|&id| check(id, &live)),
                            Uninit => {}
                        }
                    }
                }
            }
            match &b.exit.as_ref().unwrap().0 {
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
        Assign(dst, rhs) => Some((dst, rhs)),
        _ => None,
    });
    let Some((a, Use(Operand(Read(first), _)))) = assigns.next() else {
        panic!("expected a field read");
    };
    assert_eq!((first.0, first.1.as_slice()), (0, &[0, 0][..]));
    let Some((_, Make(_, args))) = assigns.next() else {
        panic!("expected both tuple operands in place");
    };
    assert!(matches!(&args[0].0, Read(p) if p.0 == a.0 && p.1.is_empty()));
    assert!(matches!(&args[1].0, Read(p) if p.0 == 0 && p.1 == [0, 1]));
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
         fn f(p: forall a. (a -> a, Tx), w: Wrap<Box<Tx>>, a: forall a. (a, bool)) {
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
