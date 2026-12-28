//! Type inference and checking for Mutual modules.
pub mod hir;
pub mod integer;
mod module;
use hir::{BinOp, Expr, ExprId, ExprKind, Place, Stmt, Type, UnOp};
pub use integer::IntTy;
pub use module::{check_module, Checked, Diagnostic};
use std::collections::HashMap;
use text_size::TextRange;

use Ty::*;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
/// Classifies a type checking failure.
pub enum ErrorKind {
    /// The required and supplied types are incompatible.
    Mismatch,
    /// Unification would construct an infinite type.
    OccursCheck,
    /// A quantified variable escapes its scope.
    SkolemEscape,
    /// A name is out of scope.
    UnboundVariable,
    /// A type name is out of scope.
    UnknownType,
    /// An integer type could not be determined.
    AmbiguousInteger,
    /// A function received the wrong number of arguments.
    ArityMismatch,
    /// An integer literal exceeds its type bounds.
    IntegerOutOfRange,
    /// The expression cannot be checked in this context.
    Unsupported,
    /// An assignment targets an immutable local.
    NotMutable,
    /// A loop control statement occurs outside a loop.
    BreakOutsideLoop,
    /// Two functions have the same name.
    DuplicateFunction,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Ty {
    Integer(IntTy),
    Bool,
    Unit,
    Meta(usize),
    Rigid(usize),
    Skolem { fresh: usize, binder: usize },
    Tuple(Vec<Ty>),
    Arr(Vec<Ty>, Box<Ty>),
    All(Vec<usize>, Box<Ty>),
}

/// A resolved expression type with lexical type variables.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InferredType {
    /// A concrete machine integer.
    Integer(IntTy),
    /// The Boolean type.
    Bool,
    /// The unit type.
    Unit,
    /// A quantified type variable identified by its binder.
    Var(usize),
    /// An ordered tuple of types.
    Tuple(Vec<Self>),
    /// The parameter types and result of a function.
    Arr(Vec<Self>, Box<Self>),
    /// Type parameter identifiers and their quantified body.
    All(Vec<usize>, Box<Self>),
}

impl Infer {
    fn resolved(&self, ty: &Ty) -> Option<InferredType> {
        use InferredType as T;
        Some(match ty {
            Integer(t) => T::Integer(*t),
            Bool => T::Bool,
            Unit => T::Unit,
            Rigid(i) | Skolem { binder: i, .. } => T::Var(*i),
            Meta(id) => return self.resolved(self.solutions.get(id)?),
            Tuple(ts) => T::Tuple(ts.iter().map(|t| self.resolved(t)).collect::<Option<_>>()?),
            Arr(ts, r) => T::Arr(
                ts.iter().map(|t| self.resolved(t)).collect::<Option<_>>()?,
                self.resolved(r)?.into(),
            ),
            All(ids, t) => T::All(ids.clone(), self.resolved(t)?.into()),
        })
    }
}

fn slot<T>(table: &mut Vec<Option<T>>, id: ExprId) -> &mut Option<T> {
    if id.0 >= table.len() {
        table.resize_with(id.0 + 1, || None);
    }
    &mut table[id.0]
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
    integers: Vec<(usize, TextRange)>,
    types: Vec<Option<Ty>>,
    recorded: Vec<ExprId>,
    literals: Vec<(ExprId, TextRange, i128)>,
    error: Option<Diagnostic>,
    result: Option<Ty>,
    loops: usize,
    globals: usize,
    lambdas: Vec<(ExprId, usize)>,
    captures: HashMap<ExprId, Vec<String>>,
    returned: bool,
}

impl Infer {
    fn type_slot(&mut self, id: ExprId) -> &mut Option<Ty> {
        let slot = slot(&mut self.types, id);
        if slot.is_none() {
            self.recorded.push(id);
        }
        slot
    }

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

    fn open(&mut self, mut t: Ty, mut skolems: Option<&mut Vec<usize>>) -> Ty {
        while let All(ids, b) = t {
            let replacements: HashMap<_, _> = ids
                .into_iter()
                .map(|i| {
                    let n = self.fresh();
                    let v = if let Some(s) = &mut skolems {
                        s.push(n);
                        Skolem {
                            fresh: n,
                            binder: i,
                        }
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
    fn unify(&mut self, a: &Ty, b: &Ty) -> Result<(), ErrorKind> {
        let (a, b) = (self.zonk(a), self.zonk(b));
        if a == b {
            return Ok(());
        }

        match (a, b) {
            (Meta(i), t) | (t, Meta(i)) => {
                if t.any(&mut |x| *x == Meta(i)) {
                    return Err(ErrorKind::OccursCheck);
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
            _ => Err(ErrorKind::Mismatch),
        }
    }

    fn unify_list(&mut self, a: &[Ty], b: &[Ty]) -> Result<(), ErrorKind> {
        if a.len() != b.len() {
            return Err(ErrorKind::Mismatch);
        }
        for (a, b) in a.iter().zip(b) {
            self.unify(a, b)?;
        }
        Ok(())
    }

    fn parts(&mut self, t: Ty, count: usize) -> Result<(Vec<Ty>, Ty), ErrorKind> {
        if let Arr(a, b) = t {
            if a.len() != count {
                return Err(ErrorKind::ArityMismatch);
            }
            return Ok((a, *b));
        }
        let args: Vec<_> = (0..count).map(|_| self.meta()).collect();
        let result = self.meta();
        self.unify(&t, &arrow(args.clone(), result.clone()))?;
        Ok((args, result))
    }

    fn escape(&self, sk: &[usize], roots: &[&Ty]) -> Result<(), ErrorKind> {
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
                    .any(&mut |x| matches!(x, Skolem { fresh, .. } if sk.contains(fresh)))
            })
        {
            return Err(ErrorKind::SkolemEscape);
        }

        Ok(())
    }

    fn sub(&mut self, a: &Ty, b: &Ty) -> Result<(), ErrorKind> {
        let mut sk = Vec::new();
        let target = self.deep(self.zonk(b), &mut sk);
        let source = self.open(self.zonk(a), None);
        let mut is_forall = |t: &Ty| matches!(t, All(..));
        if let (Tuple(xs), Tuple(ys)) = (&source, &target) {
            if xs.len() != ys.len() {
                return Err(ErrorKind::Mismatch);
            }
            for (x, y) in xs.iter().zip(ys) {
                self.sub(x, y)?;
            }
        } else if source.any(&mut is_forall) || target.any(&mut is_forall) {
            let count = match (&source, &target) {
                (Arr(args, _), _) | (_, Arr(args, _)) => args.len(),
                _ => return Err(ErrorKind::Mismatch),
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

    fn check_inner(&mut self, e: &Expr, t: &Ty) -> Result<(), ErrorKind> {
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
                self.lambda(e.id, bindings, body, Some(res))?;
            }
            ExprKind::Block(stmts, tail) => {
                self.block(stmts, tail.as_deref(), Some(&target))?;
            }
            ExprKind::If(c, a, Some(b)) => {
                self.check(c, &Bool)?;
                self.check(a, &target)?;
                self.check(b, &target)?;
            }
            _ => {
                let src = self.infer(e)?;
                self.sub(&src, &target)?
            }
        }
        self.escape(&sk, &[t])
    }

    fn infer_inner(&mut self, e: &Expr) -> Result<Ty, ErrorKind> {
        let t = match &e.kind {
            // xxx: a variable in value position always reads, so a non-`Copy` value can be
            // moved twice (`consume(x, x)`). Move tracking belongs to the planned CFG pass.
            ExprKind::Var(n) => {
                let index = self
                    .env
                    .iter()
                    .rposition(|(k, _, _)| k == n)
                    .ok_or(ErrorKind::UnboundVariable)?;
                if index >= self.globals {
                    for &(id, start) in self.lambdas.iter().rev() {
                        if index >= start {
                            break;
                        }
                        let names = self.captures.entry(id).or_default();
                        if !names.contains(n) {
                            names.push(n.clone());
                        }
                    }
                }
                self.env[index].1.clone()
            }
            ExprKind::Bool(_) => Bool,
            ExprKind::Unit => Unit,
            ExprKind::Integer { value: None, .. } => return Err(ErrorKind::IntegerOutOfRange),
            ExprKind::Integer {
                suffix: Some(name), ..
            } => Integer(*name),
            ExprKind::Integer { suffix: None, .. } => self.integer(e.span),
            ExprKind::Ann(e, t) => {
                let t = self.resolve(t)?;
                self.check(e, &t)?;
                t
            }
            ExprKind::App(f, xs) => {
                let t = self.infer(f)?;
                let (args, res) = self.parts(t, xs.len()).inspect_err(|error| {
                    if *error != ErrorKind::ArityMismatch {
                        self.error = Some(module::diagnostic(*error, f.span));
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
                arrow(args, self.lambda(e.id, bindings, body, None)?)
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
                self.loop_body(Some(cond), body)?;
                Unit
            }
            ExprKind::Loop(body) => {
                self.loop_body(None, body)?;
                if flow(body).breaks {
                    Unit
                } else {
                    self.meta()
                }
            }
            ExprKind::Break | ExprKind::Continue => {
                if self.loops == 0 {
                    return Err(ErrorKind::BreakOutsideLoop);
                }
                self.meta()
            }
            ExprKind::Return(value) => {
                self.returned = true;
                let result = self.result.clone().ok_or(ErrorKind::Unsupported)?;
                if let Some(value) = value {
                    self.check(value, &result)?;
                } else {
                    self.sub(&Unit, &result)?;
                }
                self.meta()
            }
            ExprKind::Unary(op, x) => {
                let ty = if *op == UnOp::Not {
                    Bool
                } else {
                    self.integer(e.span)
                };
                self.check(x, &ty)?;
                ty
            }
            ExprKind::Binary(op, a, b) => {
                let ty = match op {
                    BinOp::Cmp(_) => {
                        let ty = self.meta();
                        self.constrain(&ty, Constraint::Comparable)?;
                        ty
                    }
                    BinOp::Logic(_) => Bool,
                    BinOp::Arith(_) => self.integer(e.span),
                };
                self.check(a, &ty)?;
                self.check(b, &ty)?;
                if matches!(op, BinOp::Cmp(_)) {
                    Bool
                } else {
                    ty
                }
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
        Integer(name) => (name.name().into(), 3),
        Unit => ("()".into(), 3),
        Bool => ("bool".into(), 3),
        Meta(_) => unreachable!(),
        Rigid(i) | Skolem { binder: i, .. } => {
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

impl Infer {
    fn bound_type(&self, name: &str) -> Option<Ty> {
        self.vars
            .iter()
            .rev()
            .find(|(n, _)| n == name)
            .map(|(_, id)| Rigid(*id))
    }

    fn resolve(&mut self, ty: &Type) -> Result<Ty, ErrorKind> {
        Ok(match ty {
            Type::Unit => Unit,
            Type::Name(n, span) => self
                .bound_type(n)
                .or_else(|| match n.as_str() {
                    "bool" => Some(Bool),
                    name => IntTy::from_suffix(name).map(Integer),
                })
                .ok_or_else(|| {
                    self.error = Some(Diagnostic {
                        kind: ErrorKind::UnknownType,
                        message: format!("unknown type {n}"),
                        span: *span,
                        related: None,
                        help: None,
                    });
                    ErrorKind::UnknownType
                })?,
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

    fn integer(&mut self, span: TextRange) -> Ty {
        let id = self.fresh();
        self.constraints.insert(id, Constraint::Integer);
        self.integers.push((id, span));
        Meta(id)
    }

    fn constrain(&mut self, ty: &Ty, constraint: Constraint) -> Result<(), ErrorKind> {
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
            _ => Err(ErrorKind::Mismatch),
        }
    }

    fn check(&mut self, e: &Expr, t: &Ty) -> Result<(), ErrorKind> {
        self.check_inner(e, t)
            .inspect(|()| {
                self.type_slot(e.id).get_or_insert_with(|| t.clone());
            })
            .inspect_err(|kind| {
                self.error
                    .get_or_insert_with(|| module::diagnostic(*kind, e.span));
            })
    }

    fn infer(&mut self, e: &Expr) -> Result<Ty, ErrorKind> {
        self.infer_inner(e)
            .inspect(|ty| {
                *self.type_slot(e.id) = Some(ty.clone());
                if let ExprKind::Integer {
                    value: Some(value), ..
                } = &e.kind
                {
                    self.literals.push((e.id, e.span, *value));
                }
            })
            .inspect_err(|kind| {
                self.error
                    .get_or_insert_with(|| module::diagnostic(*kind, e.span));
            })
    }

    fn lambda(
        &mut self,
        id: ExprId,
        bindings: Vec<(String, Ty, bool)>,
        body: &Expr,
        expected: Option<Ty>,
    ) -> Result<Ty, ErrorKind> {
        let res = expected.clone().unwrap_or_else(|| self.meta());
        let outer = self.result.replace(res.clone());
        let loops = std::mem::take(&mut self.loops);
        let returned = std::mem::take(&mut self.returned);
        let start = self.env.len();
        self.lambdas.push((id, start));
        self.env.extend(bindings);
        let result = (|| {
            let cx = &mut *self;
            if let Some(expected) = expected {
                cx.check(body, &expected)?;
                Ok(expected)
            } else {
                let inferred = cx.infer(body)?;
                if cx.returned {
                    cx.sub(&inferred, &res).inspect_err(|kind| {
                        cx.error = Some(module::diagnostic(*kind, body.span));
                    })?;
                    Ok(res)
                } else {
                    Ok(inferred)
                }
            }
        })();
        self.env.truncate(start);
        self.lambdas.pop();
        self.returned = returned;
        self.result = outer;
        self.loops = loops;
        result
    }

    fn loop_body(&mut self, cond: Option<&Expr>, body: &Expr) -> Result<(), ErrorKind> {
        self.loops += 1;
        let result = (|| {
            if let Some(cond) = cond {
                self.check(cond, &Bool)?;
            }
            self.check(body, &Unit)
        })();
        self.loops -= 1;
        result
    }

    fn block(
        &mut self,
        stmts: &[Stmt],
        tail: Option<&Expr>,
        expected: Option<&Ty>,
    ) -> Result<Ty, ErrorKind> {
        let start = self.env.len();
        let result = (|| {
            for stmt in stmts {
                match stmt {
                    Stmt::Bind(n, mutable, e) => {
                        // An explicit annotation can introduce a local type scheme.
                        let ty = if let ExprKind::Ann(value, annotation) = &e.kind {
                            let ty = self.resolve(annotation)?;
                            self.check(value, &ty)?;
                            *self.type_slot(e.id) = Some(ty.clone());
                            ty
                        } else {
                            self.infer(e)?
                        };
                        self.env.push((n.clone(), ty, *mutable));
                    }
                    Stmt::Declare(n, annotation) => {
                        // xxx: the binding is treated as initialized, so `mut x: u8; x` type
                        // checks and fails only at run time. Definite initialization belongs to
                        // the planned CFG pass.
                        let ty = self.resolve(annotation)?;
                        self.env.push((n.clone(), ty, true));
                    }
                    Stmt::Store(Place::Var { name: n, span }, value) => {
                        let index =
                            self.env
                                .iter()
                                .rposition(|(k, _, _)| k == n)
                                .ok_or_else(|| {
                                    self.error =
                                        Some(module::diagnostic(ErrorKind::UnboundVariable, *span));
                                    ErrorKind::UnboundVariable
                                })?;
                        let captured = index >= self.globals
                            && self.lambdas.last().is_some_and(|(_, start)| index < *start);
                        if captured || !self.env[index].2 {
                            let mut diagnostic = module::diagnostic(ErrorKind::NotMutable, *span);
                            if captured {
                                diagnostic.help =
                                    Some("closures capture by value; return the new value instead");
                            }
                            self.error = Some(diagnostic);
                            return Err(ErrorKind::NotMutable);
                        }
                        let ty = self.env[index].1.clone();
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
                (None, _) if stmts.iter().any(|s| !stmt_flow(s).next) => Ok(self.meta()),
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

// Possible exits relevant to the immediately enclosing loop.
#[derive(Clone, Copy)]
struct Flow {
    next: bool,
    breaks: bool,
}

impl Flow {
    const NEXT: Self = Self {
        next: true,
        breaks: false,
    };
    const STOP: Self = Self {
        next: false,
        breaks: false,
    };

    fn then(self, following: Self) -> Self {
        Self {
            next: self.next && following.next,
            breaks: self.breaks || (self.next && following.breaks),
        }
    }

    fn either(self, other: Self) -> Self {
        Self {
            next: self.next || other.next,
            breaks: self.breaks || other.breaks,
        }
    }
}

fn stmt_flow(stmt: &Stmt) -> Flow {
    match stmt {
        Stmt::Bind(_, _, e) | Stmt::Store(_, e) | Stmt::Expr(e) => flow(e),
        Stmt::Declare(..) => Flow::NEXT,
    }
}

fn flow(e: &Expr) -> Flow {
    use ExprKind as E;
    match &e.kind {
        E::Break => Flow {
            next: false,
            breaks: true,
        },
        E::Continue => Flow::STOP,
        E::Return(value) => value.as_deref().map_or(Flow::NEXT, flow).then(Flow::STOP),
        E::Block(stmts, tail) => stmts
            .iter()
            .map(stmt_flow)
            .chain(tail.as_deref().map(flow))
            .fold(Flow::NEXT, Flow::then),
        E::If(cond, yes, no) => {
            let alternative = || no.as_deref().map_or(Flow::NEXT, flow);
            let branches = match cond.kind {
                E::Bool(true) => flow(yes),
                E::Bool(false) => alternative(),
                _ => flow(yes).either(alternative()),
            };
            flow(cond).then(branches)
        }
        E::While(cond, body) => {
            let test = flow(cond);
            Flow {
                next: test.breaks
                    || (test.next && (!matches!(cond.kind, E::Bool(true)) || flow(body).breaks)),
                breaks: false,
            }
        }
        E::Loop(body) => Flow {
            next: flow(body).breaks,
            breaks: false,
        },
        E::Unary(_, x) | E::Ann(x, _) => flow(x),
        E::App(f, args) => args.iter().map(flow).fold(flow(f), Flow::then),
        E::Binary(BinOp::Logic(op), left, right) => {
            let rhs = match left.kind {
                E::Bool(b) if b == (*op == hir::LogicOp::Or) => Flow::NEXT,
                E::Bool(_) => flow(right),
                _ => Flow::NEXT.either(flow(right)),
            };
            flow(left).then(rhs)
        }
        E::Binary(_, left, right) => flow(left).then(flow(right)),
        E::Lam(..) | E::Unit | E::Bool(_) | E::Integer { .. } | E::Var(_) => Flow::NEXT,
    }
}
