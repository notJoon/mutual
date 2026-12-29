//! Lowers checked expressions to basic blocks with explicit storage lifetimes.
use crate::RuntimeKind;
use infer::hir::{
    self, Arm, BinOp, Builtin, Expr, ExprKind as E, LogicOp, Pattern, Place::Var, Stmt, Type,
};
use infer::{integer::Integer, Checked, InferredType as T};
use syntax::TextRange;
use {Action::*, Exit::*, Input::*, Rhs::*};

pub(crate) type Id = u32;
type BlockId = usize;

#[derive(Debug, Clone, Default)]
pub(crate) struct Local {
    /// The binding name, or `None` for a temporary.
    pub name: Option<String>,
    /// May hold a non-scalar value, so dropping the local must clear its register.
    pub closure: bool,
    /// Declared without a value (`mut x: T`), so reads check initialization at runtime.
    pub unset: bool,
    /// Persists across REPL submissions and receives neither `Live` nor `Drop`.
    pub saved: bool,
}

fn local(name: Option<&str>, closure: bool, unset: bool, saved: bool) -> Local {
    Local {
        name: name.map(Into::into),
        closure,
        unset,
        saved,
    }
}

/// A local followed by a path of field indices.
#[derive(Debug, Clone)]
pub(crate) struct Place(pub Id, pub Vec<usize>);

/// The value an operand reads, without its source range.
#[derive(Debug, Clone)]
pub(crate) enum Input {
    Read(Place),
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
    result: Id,
}

struct Builder<'a> {
    types: &'a Checked,
    type_params: &'a [String],
    saved: bool,
    graph: Graph,
    current: Option<BlockId>,
    live: Vec<Id>,
    names: Vec<(String, Place)>,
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

fn declared_closure(ty: &Type, params: &[String]) -> bool {
    !matches!(ty, Type::Unit)
        && !matches!(ty, Type::Name(n, _) if !params.contains(n) && Type::is_primitive(n))
}

/// Builds a graph. Debug builds verify it and panic on a violation.
fn build(types: &Checked, tp: &[String], locals: Vec<Local>, body: &Expr, saved: bool) -> Graph {
    let mut b = Builder {
        types,
        type_params: tp,
        saved,
        current: Some(0),
        graph: Graph::default(),
        live: vec![],
        names: vec![],
        loops: vec![],
    };
    b.block();
    b.graph.result = locals.len() as Id;
    for l in locals {
        b.alloc(l);
    }
    b.graph.locals.push(local(None, true, false, false));
    b.ret(Some(body), strip(body).span);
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
        if let Some(n) = &l.name {
            self.names.push((n.clone(), Place(id, vec![])));
        }
        self.graph.locals.push(l);
        id
    }

    fn slot(&mut self, is_closure: bool) -> Id {
        self.alloc(local(None, is_closure, false, false))
    }

    fn temp(&mut self, e: &Expr) -> Id {
        let id = self.slot(closure(self.types.type_at(e.id)));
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

    fn resolve(&self, name: &str) -> Option<Place> {
        self.names
            .iter()
            .rev()
            .find_map(|(n, p)| (n == name).then(|| p.clone()))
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
                .map(Read)
                .or(Builtin::named(n).map(Builtin))?,
            E::Field(x, _) => {
                if let Operand(Read(mut p), mut s) = self.atomic(x)? {
                    if let E::Var(_) = strip(x).kind {
                        s = x.span;
                    }
                    p.1.extend(self.types.path(inner.id));
                    return Some(Operand(Read(p), s));
                }
                return None;
            }
            _ => return None,
        };
        Some(Operand(v, inner.span))
    }

    fn operand(&mut self, e: &Expr, snapshot: bool) -> Operand {
        match self.atomic(e) {
            Some(v) if !snapshot || !matches!(v.0, Read(_)) => v,
            _ => read_id(self.temp(e), strip(e).span),
        }
    }

    fn operands<'e>(&mut self, xs: impl IntoIterator<Item = &'e Expr>) -> Vec<Operand> {
        let xs: Vec<_> = xs.into_iter().collect();
        let last = xs.iter().rposition(|a| {
            !self
                .atomic(a)
                .is_some_and(|v| !matches!(v.0, Read(p) if self.graph.locals[p.0 as usize].unset))
        });
        xs.into_iter()
            .enumerate()
            .map(|(i, a)| self.operand(a, last.is_some_and(|l| i < l)))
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
        let dst = dest.unwrap_or_else(|| self.slot(closure(self.types.type_at(e.id))));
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
                self.branch_on(no, span, |b| b.operand(c, false));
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
                self.ret(v.as_deref(), span);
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
                let mut ops = self.operands([&**x, &**y]);
                Some(Binary(*op, ops.remove(0), ops.remove(0)))
            }
            E::Unary(op, x) => Some(Unary(*op, self.operand(x, false))),
            E::Field(x, _) if self.atomic(e).is_none() => {
                let p = Place(self.temp(x), self.types.path(e.id).to_vec());
                Some(Use(Operand(Read(p), x.span)))
            }
            E::Make(shape, args) => {
                let mut fields = vec![Operand(Unit, span); args.len()];
                for ((f, _), op) in args.iter().zip(self.operands(args.iter().map(|(_, a)| a))) {
                    fields[*f] = op;
                }
                Some(Make(shape.clone(), fields))
            }
            E::Method(_, args, _) => {
                let f = Function(self.types.target(e.id).unwrap() as Id);
                Some(Call(Operand(f, span), self.operands(args)))
            }
            E::App(f, args) => {
                let mut ops = self.operands(std::iter::once(&**f).chain(args));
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
            _ => self.atomic(e).map(Use).or_else(|| {
                self.end(Fail(RuntimeKind::InvalidValue), span);
                None
            }),
        };
        if let Some(rhs) = rhs {
            self.assign(dst, rhs, span);
        }
        self.leave(mark, span);
    }

    fn lambda(&mut self, e: &Expr, ps: &[(String, Option<Type>)], cs: &[String], b: &Expr) -> Rhs {
        let mut ty = self.types.type_at(e.id);
        while let Some(T::All(_, t)) = ty {
            ty = Some(t);
        }
        let args = match ty {
            Some(T::Arr(a, _)) => &a[..],
            _ => &[],
        };
        let mut locals: Vec<_> = ps
            .iter()
            .enumerate()
            .map(|(i, (n, _))| local(Some(n), closure(args.get(i)), false, false))
            .collect();
        let ids = cs
            .iter()
            .map(|n| {
                let p = self.resolve(n).expect("checked capture");
                let id = if p.1.is_empty() {
                    p.0
                } else {
                    let id = self.slot(true);
                    self.assign(id, Use(Operand(Read(p), e.span)), e.span);
                    id
                };
                let l = &self.graph.locals[id as usize];
                locals.push(local(Some(n), l.closure, l.unset, false));
                id
            })
            .collect();
        let g = build(self.types, self.type_params, locals, b, false);
        Closure(Box::new(g), ids)
    }

    fn optional(&mut self, e: Option<&Expr>, dst: Id, span: TextRange) {
        match e {
            Some(e) => self.expr(e, Some(dst)),
            None => self.assign(dst, Use(Operand(Unit, span)), span),
        }
    }

    fn ret(&mut self, v: Option<&Expr>, span: TextRange) {
        self.optional(v, self.graph.result, span);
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
            self.expr(x, None);
            return self.end(Fail(RuntimeKind::InvalidValue), span);
        }
        // TODO: 3단계에서 가드의 뿌리 저장을 거부하는 규칙으로 대체.
        let clean = |id: Id| {
            let root = self.graph.locals[id as usize].name.as_slice();
            !arms.iter().any(|Arm(_, g, _)| {
                g.as_ref()
                    .is_some_and(|g| !hir::free_vars(root, &[], g).is_empty())
            })
        };
        let (src, source) = match self.atomic(x) {
            Some(Operand(Read(p), s)) if clean(p.0) => (p, s),
            _ => (Place(self.temp(x), vec![]), strip(x).span),
        };
        let (input, end) = (Operand(Read(src.clone()), source), self.block());
        for Arm(p, guard, body) in arms {
            let (names, miss) = (self.names.len(), self.block());
            self.branch_on(miss, span, |b| {
                let flag = b.slot(false);
                b.assign(flag, Matches(input.clone(), p.clone()), span);
                read_id(flag, span)
            });
            let mut bindings = vec![];
            projections(p, &src, &mut bindings);
            if let Some(g) = guard {
                self.names.extend(bindings.iter().cloned());
                self.branch_on(miss, g.span, |b| b.operand(g, false));
                self.names.truncate(names);
            }
            let arm_mark = self.live.len();
            for (n, p) in bindings {
                let id = self.alloc(local(Some(&n), true, false, false));
                self.assign(id, Use(Operand(Read(p), span)), span);
            }
            self.expr(body, Some(dst));
            self.leave(arm_mark, span);
            self.names.truncate(names);
            self.next(Goto(end), span, miss);
        }
        self.next(Fail(RuntimeKind::InvalidValue), span, end);
    }

    fn stmt(&mut self, s: &Stmt, saved: bool) {
        match s {
            Stmt::Bind(n, _, e) => {
                let c = closure(self.types.type_at(e.id));
                let id = self.alloc(local(None, c, false, saved));
                self.expr(e, Some(id));
                self.graph.locals[id as usize].name = Some(n.clone());
                self.names.push((n.clone(), Place(id, vec![])));
            }
            Stmt::Declare(n, ty) => {
                let c = declared_closure(ty, self.type_params);
                let id = self.alloc(local(Some(n), c, true, saved));
                self.assign(id, Uninit, TextRange::default());
            }
            Stmt::Destructure(p, span, e) => {
                let (pos, src) = (self.live.len(), self.temp(e));
                let mut bindings = vec![];
                projections(p, &Place(src, vec![]), &mut bindings);
                for (n, field) in bindings {
                    let id = self.alloc(local(Some(&n), true, false, saved));
                    self.assign(id, Use(Operand(Read(field), *span)), *span);
                }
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
                let (mark, input) = (self.live.len(), self.operand(e, false));
                let mut p = self.resolve(name).expect("checked assignment");
                if !fields.is_empty() {
                    p.1.extend(self.types.path(*id));
                }
                self.step(Assign(p, Use(input)), *span);
                self.leave(mark, *span);
            }
            Stmt::Expr(e) => self.expr(e, None),
        }
    }
}

fn projections(p: &Pattern, src: &Place, out: &mut Vec<(String, Place)>) {
    match p {
        Pattern::Any(Some(n)) => out.push((n.clone(), src.clone())),
        Pattern::Product(_, ps) => {
            for (i, p) in ps.iter().enumerate() {
                let mut field = src.clone();
                field.1.push(i);
                projections(p, &field, out);
            }
        }
        _ => {}
    }
}

/// Lowers one checked function with its parameters in calling-convention order.
/// Debug builds verify the graph and panic on a violation.
pub(crate) fn function(types: &Checked, f: &hir::Function) -> Graph {
    let locals = f
        .params
        .iter()
        .map(|(n, ty)| local(Some(n), declared_closure(ty, &f.type_params), false, false))
        .collect();
    build(types, &f.type_params, locals, &f.body, false)
}

/// Lowers a submission with its persistent locals kept across calls.
/// Debug builds verify the graph and panic on a violation.
pub(crate) fn chunk(types: &Checked, e: &Expr, locals: Vec<Local>) -> Graph {
    build(types, &[], locals, e, true)
}

#[cfg(debug_assertions)]
impl Graph {
    /// Requires every block to have an exit. In blocks reachable from entry:
    /// - Incoming live sets must agree at joins.
    /// - Each local may have at most one `Live`; saved locals and the result have none.
    /// - Reads, writes and captures require a live local, a saved local or the result.
    /// - Only live locals may be dropped, and all live IDs must be below each scope bound.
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
                if let Read(p) = &v.0 {
                    check(p.0, live);
                }
            };
            for (step, _) in &b.steps {
                match step {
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
