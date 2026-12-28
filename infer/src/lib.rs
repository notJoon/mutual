pub mod hir;
pub mod integer;
mod module;
mod parse;
use hir::{Expr, ExprKind, Span, Stmt, Type};
pub use module::{check_module, Checked, Diagnostic};
use std::collections::HashMap;
use InferredType as Ty;
use Ty::*;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Mismatch,
    OccursCheck,
    SkolemEscape,
    UnboundVariable,
    Parse,
    NestingLimit,
    AmbiguousInteger,
    ArityMismatch,
    IntegerOutOfRange,
    Unsupported,
    NotMutable,
    BreakOutsideLoop,
    DuplicateFunction,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InferredType {
    Integer(String),
    Bool,
    Unit,
    Meta(usize),
    Rigid(usize),
    Tuple(Vec<Ty>),
    Arr(Vec<Ty>, Box<Ty>),
    All(Vec<usize>, Box<Ty>),
}

fn arrow(a: Vec<Ty>, b: Ty) -> Ty {
    Arr(a, b.into())
}

impl Ty {
    fn map(&self, f: &mut impl FnMut(&Ty) -> Option<Ty>) -> Ty {
        if let Some(t) = f(self) {
            return t;
        }
        match self {
            Tuple(a) => Tuple(a.iter().map(|x| x.map(f)).collect()),
            Arr(a, b) => arrow(a.iter().map(|x| x.map(f)).collect(), b.map(f)),
            All(ids, b) => All(ids.clone(), b.map(f).into()),
            t => t.clone(),
        }
    }

    fn any(&self, p: &mut impl FnMut(&Ty) -> bool) -> bool {
        p(self)
            || match self {
                Tuple(a) => a.iter().any(|x| x.any(p)),
                Arr(a, b) => a.iter().any(|x| x.any(p)) || b.any(p),
                All(_, b) => b.any(p),
                _ => false,
            }
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Constraint {
    Comparable,
    Integer,
}

#[derive(Default)]
struct Infer {
    next: usize,
    solutions: HashMap<usize, Ty>,
    env: Vec<(String, Ty, bool)>,
    vars: Vec<(String, usize)>,
    constraints: HashMap<usize, Constraint>,
    integers: Vec<(usize, Span)>,
    types: HashMap<Span, Ty>,
    literals: Vec<(Span, String)>,
    error_span: Option<Span>,
    result: Option<Ty>,
    loops: usize,
    returned: bool,
}

impl Infer {
    fn fresh(&mut self) -> usize {
        let id = self.next;
        self.next += 1;
        id
    }

    fn meta(&mut self) -> Ty {
        Meta(self.fresh())
    }

    fn zonk(&self, t: &Ty) -> Ty {
        t.map(&mut |v| {
            if let Meta(id) = v {
                self.solutions.get(id).map(|s| self.zonk(s))
            } else {
                None
            }
        })
    }

    fn infer_sigma(&mut self, expr: &Expr) -> Result<Ty, Error> {
        let inferred = self.infer(expr)?;
        let env: Vec<_> = self.env.iter().map(|(_, t, _)| self.zonk(t)).collect();
        let mut ids = Vec::new();
        let body = self.zonk(&inferred).map(&mut |v| match v {
            Meta(id) if !env.iter().any(|t| t.any(&mut |node| node == v)) => {
                if !ids.contains(id) {
                    ids.push(*id);
                }
                Some(Rigid(*id))
            }
            _ => None,
        });

        if ids.is_empty() {
            return Ok(body);
        }
        Ok(All(ids, body.into()))
    }

    fn open(&mut self, mut t: Ty, mut skolems: Option<&mut Vec<usize>>) -> Ty {
        while let All(ids, b) = t {
            let replacements: HashMap<_, _> = ids
                .into_iter()
                .map(|i| {
                    let n = self.fresh();
                    let v = if let Some(s) = &mut skolems {
                        s.push(n);
                        Rigid(n)
                    } else {
                        Meta(n)
                    };
                    (i, v)
                })
                .collect();
            t = b.map(&mut |x| {
                if let Rigid(i) = x {
                    replacements.get(i).cloned()
                } else {
                    None
                }
            });
        }
        t
    }

    // pr moves only result-side quantifiers past arrows. Fresh IDs prevent capture.
    fn deep(&mut self, t: Ty, sk: &mut Vec<usize>) -> Ty {
        match self.open(t, Some(sk)) {
            Arr(a, b) => arrow(a, self.deep(*b, sk)),
            t => t,
        }
    }

    // Both arguments are free of forall after zonking.
    fn unify(&mut self, a: &Ty, b: &Ty) -> Result<(), Error> {
        let (a, b) = (self.zonk(a), self.zonk(b));
        if a == b {
            return Ok(());
        }

        match (a, b) {
            (Meta(i), t) | (t, Meta(i)) => {
                if t.any(&mut |x| *x == Meta(i)) {
                    return Err(Error::OccursCheck);
                }
                if let Some(constraint) = self.constraints.remove(&i) {
                    self.constrain(&t, constraint)?;
                }
                self.solutions.insert(i, t);
                Ok(())
            }
            (Arr(a, b), Arr(c, d)) => {
                self.unify_list(&a, &c)?;
                self.unify(&b, &d)
            }
            (Tuple(a), Tuple(b)) => self.unify_list(&a, &b),
            _ => Err(Error::Mismatch),
        }
    }

    fn unify_list(&mut self, a: &[Ty], b: &[Ty]) -> Result<(), Error> {
        if a.len() != b.len() {
            return Err(Error::Mismatch);
        }
        for (a, b) in a.iter().zip(b) {
            self.unify(a, b)?;
        }
        Ok(())
    }

    fn parts(&mut self, t: Ty, count: usize) -> Result<(Vec<Ty>, Ty), Error> {
        if let Arr(a, b) = t {
            if a.len() != count {
                return Err(Error::ArityMismatch);
            }
            return Ok((a, *b));
        }
        let args: Vec<_> = (0..count).map(|_| self.meta()).collect();
        let result = self.meta();
        self.unify(&t, &arrow(args.clone(), result.clone()))?;
        Ok((args, result))
    }

    fn escape(&self, sk: &[usize], roots: &[&Ty]) -> Result<(), Error> {
        if sk.is_empty() {
            return Ok(());
        }
        if self
            .env
            .iter()
            .map(|(_, t, _)| t)
            .chain(roots.iter().copied())
            .any(|t| {
                self.zonk(t)
                    .any(&mut |x| matches!(x,Rigid(i) if sk.contains(i)))
            })
        {
            return Err(Error::SkolemEscape);
        }

        Ok(())
    }
    fn sub(&mut self, a: &Ty, b: &Ty) -> Result<(), Error> {
        let mut sk = Vec::new();
        let target = self.deep(self.zonk(b), &mut sk);
        let source = self.open(self.zonk(a), None);
        let mut is_forall = |t: &Ty| matches!(t, All(..));
        if source.any(&mut is_forall) || target.any(&mut is_forall) {
            let count = match (&source, &target) {
                (Arr(args, _), _) | (_, Arr(args, _)) => args.len(),
                _ => return Err(Error::Mismatch),
            };
            let (a1, r1) = self.parts(source, count)?;
            let (a2, r2) = self.parts(target, count)?;
            for (a, b) in a2.iter().zip(&a1) {
                self.sub(a, b)?;
            }
            self.sub(&r1, &r2)?;
        } else {
            self.unify(&source, &target)?;
        }
        self.escape(&sk, &[a, b])
    }

    fn check_inner(&mut self, e: &Expr, t: &Ty) -> Result<(), Error> {
        let mut sk = Vec::new();
        let target = self.deep(self.zonk(t), &mut sk);
        match &e.kind {
            ExprKind::Lam(params, body) => {
                let (args, res) = self.parts(target, params.len())?;
                let mut bindings = Vec::new();
                for ((name, ann), arg) in params.iter().zip(args) {
                    let ty = if let Some(ann) = ann {
                        let annotated = self.resolve(ann)?;
                        self.sub(&arg, &annotated)?;
                        annotated
                    } else {
                        arg
                    };
                    bindings.push((name.clone(), ty, false));
                }
                self.lambda(bindings, body, Some(res))?;
            }
            ExprKind::Block(stmts, tail) => {
                self.block(stmts, tail.as_deref(), Some(&target))?;
            }
            ExprKind::If(c, a, Some(b)) => {
                self.check(c, &Bool)?;
                self.check(a, &target)?;
                self.check(b, &target)?;
            }
            ExprKind::Let(n, r, b) => {
                let scheme = self.infer_sigma(r)?;
                self.with_binding(n, scheme, |cx| cx.check(b, &target))?;
            }
            _ => {
                let src = self.infer(e)?;
                self.sub(&src, &target)?
            }
        }
        self.escape(&sk, &[t])
    }

    fn with_binding<T>(&mut self, name: &str, ty: Ty, body: impl FnOnce(&mut Self) -> T) -> T {
        self.env.push((name.into(), ty, false));
        let result = body(self);
        self.env.pop();
        result
    }

    fn infer_inner(&mut self, e: &Expr) -> Result<Ty, Error> {
        let t = match &e.kind {
            ExprKind::Var(n) => self
                .env
                .iter()
                .rev()
                .find(|(k, _, _)| k == n)
                .ok_or(Error::UnboundVariable)?
                .1
                .clone(),
            ExprKind::Bool(_) => Bool,
            ExprKind::Unit => Unit,
            ExprKind::Integer(_, Some(name)) => Integer(name.clone()),
            ExprKind::Integer(_, None) => self.integer(e.span),
            ExprKind::Ann(e, t) => {
                let t = self.resolve(t)?;
                self.check(e, &t)?;
                t
            }
            ExprKind::App(f, xs) => {
                let t = self.infer(f)?;
                let (args, res) = self.parts(t, xs.len()).inspect_err(|error| {
                    if *error != Error::ArityMismatch {
                        self.error_span = Some(f.span);
                    }
                })?;
                for (x, a) in xs.iter().zip(&args) {
                    self.check(x, a)?;
                }
                res
            }
            ExprKind::Lam(params, body) => {
                let mut args = Vec::new();
                let mut bindings = Vec::new();
                for (name, annotation) in params {
                    let arg = annotation
                        .as_ref()
                        .map(|a| self.resolve(a))
                        .transpose()?
                        .unwrap_or_else(|| self.meta());
                    args.push(arg.clone());
                    bindings.push((name.clone(), arg, false));
                }
                arrow(args, self.lambda(bindings, body, None)?)
            }
            ExprKind::Block(stmts, tail) => self.block(stmts, tail.as_deref(), None)?,
            ExprKind::If(cond, yes, no) => {
                self.check(cond, &Bool)?;
                if let Some(no) = no {
                    let ty = self.infer(yes)?;
                    self.check(no, &ty)?;
                    ty
                } else {
                    self.check(yes, &Unit)?;
                    Unit
                }
            }
            ExprKind::While(cond, body) => {
                self.check(cond, &Bool)?;
                self.loop_body(body)?;
                Unit
            }
            ExprKind::Loop(body) => {
                self.loop_body(body)?;
                Unit
            }
            ExprKind::Break | ExprKind::Continue => {
                if self.loops == 0 {
                    return Err(Error::BreakOutsideLoop);
                }
                self.meta()
            }
            ExprKind::Return(value) => {
                self.returned = true;
                let result = self.result.clone().ok_or(Error::Unsupported)?;
                if let Some(value) = value {
                    self.check(value, &result)?;
                } else {
                    self.sub(&Unit, &result)?;
                }
                self.meta()
            }
            ExprKind::Unary(op, x) => {
                let ty = if op == "!" {
                    Bool
                } else {
                    self.integer(e.span)
                };
                self.check(x, &ty)?;
                ty
            }
            ExprKind::Binary(op, a, b) => {
                let comparison = matches!(op.as_str(), "==" | "!=" | "<" | "<=" | ">" | ">=");
                let ty = if comparison {
                    let ty = self.meta();
                    self.constrain(&ty, Constraint::Comparable)?;
                    ty
                } else if matches!(op.as_str(), "&&" | "||") {
                    Bool
                } else {
                    self.integer(e.span)
                };
                self.check(a, &ty)?;
                self.check(b, &ty)?;
                if comparison {
                    Bool
                } else {
                    ty
                }
            }
            ExprKind::Let(n, r, b) => {
                let scheme = self.infer_sigma(r)?;
                return self.with_binding(n, scheme, |cx| cx.infer(b));
            }
        };
        Ok(self.open(self.zonk(&t), None))
    }
}

fn tuple_text(args: &[Ty], names: &mut HashMap<usize, String>) -> String {
    let items = args
        .iter()
        .map(|t| render(t, 0, names))
        .collect::<Vec<_>>()
        .join(", ");
    if args.len() == 1 {
        format!("({items},)")
    } else {
        format!("({items})")
    }
}

fn render(t: &Ty, prec: u8, names: &mut HashMap<usize, String>) -> String {
    let (s, p) = match t {
        Integer(name) => (name.clone(), 3),
        Unit => ("()".into(), 3),
        Bool => ("Bool".into(), 3),
        Meta(_) => unreachable!(),
        Rigid(i) => {
            let mut k = names.len();
            let mut name = String::new();
            loop {
                name.insert(0, (b'a' + (k % 26) as u8) as char);
                if k < 26 {
                    break;
                }
                k = k / 26 - 1
            }
            (names.entry(*i).or_insert(name).clone(), 3)
        }
        Tuple(items) => (tuple_text(items, names), 3),
        Arr(args, b) => {
            let domain = match args.as_slice() {
                [arg @ (Tuple(_) | Unit)] => format!("({})", render(arg, 2, names)),
                [arg] => render(arg, 2, names),
                args => tuple_text(args, names),
            };
            (format!("{domain} -> {}", render(b, 1, names)), 1)
        }
        All(ids, b) => {
            let body = render(b, 0, names);
            let mut order = Vec::new();
            b.any(&mut |x| {
                if let Rigid(i) = x {
                    if ids.contains(i) && !order.contains(i) {
                        order.push(*i)
                    }
                }
                false
            });
            for i in ids {
                if !order.contains(i) {
                    render(&Rigid(*i), 0, names);
                    order.push(*i)
                }
            }
            (
                format!(
                    "forall {}. {}",
                    order
                        .iter()
                        .map(|i| names[i].as_str())
                        .collect::<Vec<_>>()
                        .join(" "),
                    body
                ),
                0,
            )
        }
    };

    if p < prec {
        return format!("({s})");
    }
    s
}

/// Infers a closed expression. Expression and type syntax allow up to 64 nested
/// levels, counting the outer expression and each left-associated application. Exceeding this returns `Error::NestingLimit`.
pub fn infer_str(src: &str) -> Result<String, Error> {
    let e = parse::parse(src)?;
    let mut cx = Infer::default();
    let scheme = cx.infer_sigma(&e)?;
    Ok(render(&scheme, 0, &mut HashMap::new()))
}

impl Infer {
    fn resolve(&mut self, ty: &Type) -> Result<Ty, Error> {
        Ok(match ty {
            Type::Name(n) => {
                if let Some((_, id)) = self.vars.iter().rev().find(|(k, _)| k == n) {
                    Rigid(*id)
                } else {
                    match n.as_str() {
                        "()" => Unit,
                        "bool" => Bool,
                        n if hir::integer_type(n) || n == "Int" => Integer(n.into()),
                        _ => return Err(Error::UnboundVariable),
                    }
                }
            }
            Type::Tuple(a) => Tuple(
                a.iter()
                    .map(|t| self.resolve(t))
                    .collect::<Result<_, _>>()?,
            ),
            Type::Arrow(a, b) => arrow(
                a.iter()
                    .map(|t| self.resolve(t))
                    .collect::<Result<_, _>>()?,
                self.resolve(b)?,
            ),
            Type::Forall(names, body) => {
                let start = self.vars.len();
                let ids = self.bind_types(names);
                let body = self.resolve(body);
                self.vars.truncate(start);
                All(ids, body?.into())
            }
        })
    }

    fn bind_types(&mut self, names: &[String]) -> Vec<usize> {
        names
            .iter()
            .map(|n| {
                let id = self.fresh();
                self.vars.push((n.clone(), id));
                id
            })
            .collect()
    }

    fn integer(&mut self, span: Span) -> Ty {
        let id = self.fresh();
        self.constraints.insert(id, Constraint::Integer);
        self.integers.push((id, span));
        Meta(id)
    }

    fn constrain(&mut self, ty: &Ty, constraint: Constraint) -> Result<(), Error> {
        match ty {
            Meta(id) => {
                let entry = self.constraints.entry(*id).or_insert(constraint);
                if constraint == Constraint::Integer {
                    *entry = constraint;
                }
                Ok(())
            }
            Integer(_) => Ok(()),
            Bool | Unit if constraint == Constraint::Comparable => Ok(()),
            _ => Err(Error::Mismatch),
        }
    }

    fn check(&mut self, e: &Expr, t: &Ty) -> Result<(), Error> {
        self.check_inner(e, t)
            .inspect(|()| {
                self.types.entry(e.span).or_insert_with(|| t.clone());
            })
            .inspect_err(|_| {
                self.error_span.get_or_insert(e.span);
            })
    }

    fn infer(&mut self, e: &Expr) -> Result<Ty, Error> {
        self.infer_inner(e)
            .inspect(|ty| {
                self.types.insert(e.span, ty.clone());
                if let ExprKind::Integer(text, _) = &e.kind {
                    self.literals.push((e.span, text.clone()));
                }
            })
            .inspect_err(|_| {
                self.error_span.get_or_insert(e.span);
            })
    }

    fn lambda(
        &mut self,
        bindings: Vec<(String, Ty, bool)>,
        body: &Expr,
        expected: Option<Ty>,
    ) -> Result<Ty, Error> {
        let res = expected.clone().unwrap_or_else(|| self.meta());
        let outer = self.result.replace(res.clone());
        let loops = std::mem::take(&mut self.loops);
        let returned = std::mem::take(&mut self.returned);
        let start = self.env.len();
        self.env.extend(bindings);
        let result = (|| {
            let cx = &mut *self;
            if let Some(expected) = expected {
                cx.check(body, &expected)?;
                Ok(expected)
            } else {
                let inferred = cx.infer(body)?;
                if cx.returned {
                    cx.sub(&inferred, &res).inspect_err(|_| {
                        cx.error_span = Some(body.span);
                    })?;
                    Ok(res)
                } else {
                    Ok(inferred)
                }
            }
        })();
        self.env.truncate(start);
        self.returned = returned;
        self.result = outer;
        self.loops = loops;
        result
    }

    fn loop_body(&mut self, body: &Expr) -> Result<(), Error> {
        self.loops += 1;
        let result = self.check(body, &Unit);
        self.loops -= 1;
        result
    }

    fn block(
        &mut self,
        stmts: &[Stmt],
        tail: Option<&Expr>,
        expected: Option<&Ty>,
    ) -> Result<Ty, Error> {
        let start = self.env.len();
        let result = (|| {
            for stmt in stmts {
                match stmt {
                    Stmt::Bind(n, mutable, e) => {
                        // An explicit annotation can introduce a local type scheme.
                        let ty = if let ExprKind::Ann(value, annotation) = &e.kind {
                            let ty = self.resolve(annotation)?;
                            self.check(value, &ty)?;
                            self.types.insert(e.span, ty.clone());
                            ty
                        } else {
                            self.infer(e)?
                        };
                        self.env.push((n.clone(), ty, *mutable));
                    }
                    Stmt::Declare(n, annotation) => {
                        let ty = self.resolve(annotation)?;
                        self.env.push((n.clone(), ty, true));
                    }
                    Stmt::Store(place, value) => {
                        let ExprKind::Var(n) = &place.kind else {
                            return Err(Error::Unsupported);
                        };
                        let entry = self.env.iter().rev().find(|(k, _, _)| k == n);
                        let ty = match entry {
                            Some((_, ty, true)) => ty.clone(),
                            _ => {
                                self.error_span = Some(place.span);
                                return Err(if entry.is_some() {
                                    Error::NotMutable
                                } else {
                                    Error::UnboundVariable
                                });
                            }
                        };
                        self.types.insert(place.span, ty.clone());
                        self.check(value, &ty)?;
                    }
                    Stmt::Expr(e) => {
                        self.infer(e)?;
                    }
                }
            }
            match (tail, expected) {
                (Some(e), Some(t)) => {
                    self.check(e, t)?;
                    Ok(t.clone())
                }
                (Some(e), None) => self.infer(e),
                (None, _) if stmts.iter().any(stmt_exits) => Ok(self.meta()),
                (None, Some(t)) => {
                    self.sub(&Unit, t)?;
                    Ok(Unit)
                }
                (None, None) => Ok(Unit),
            }
        })();
        self.env.truncate(start);
        result
    }
}

fn stmt_exits(stmt: &Stmt) -> bool {
    match stmt {
        Stmt::Bind(_, _, e) | Stmt::Store(_, e) | Stmt::Expr(e) => exits(e),
        Stmt::Declare(..) => false,
    }
}

fn exits(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Return(_) | ExprKind::Break | ExprKind::Continue => true,
        ExprKind::Block(stmts, tail) => {
            stmts.iter().any(stmt_exits) || tail.as_deref().is_some_and(exits)
        }
        ExprKind::If(cond, yes, no) => {
            exits(cond) || (exits(yes) && no.as_deref().is_some_and(exits))
        }
        ExprKind::While(cond, _) | ExprKind::Unary(_, cond) | ExprKind::Ann(cond, _) => exits(cond),
        ExprKind::App(f, args) => exits(f) || args.iter().any(exits),
        ExprKind::Binary(op, left, right) => {
            exits(left) || (!matches!(op.as_str(), "&&" | "||") && exits(right))
        }
        _ => false,
    }
}
