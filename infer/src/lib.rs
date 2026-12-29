//! Type inference and checking for Mutual modules.
//!
//! Use [`check_module`] for a complete module or [`Session`] to check successive fragments.
//!
//! NOTE: Arbitrary rank types come with these limits.
//! - Polymorphism comes only from annotations. Local bindings never acquire new quantifiers
//!   through inference. An immutable local keeps any declared `forall` in its initializer's type.
//! - A `mut` binding inferred from an initializer shares one instantiation across all uses.
//!   An explicit declaration or an annotated initializer keeps its annotated type.
//! - Instantiation is predicative. Type variables take only monotypes, which contain no
//!   `forall`. The same holds for nominal type arguments, including the argument of `Box`.
//! - In inference mode, `if` and `match` stay polymorphic only when every branch is.
//!   Mixed branches are instantiated and joined as monotypes.
//! - A polymorphic argument has no single type known at its call site, so a backend cannot
//!   monomorphize every function as Rust does. It needs a uniform value representation,
//!   such as boxing or dictionary passing.
//!
//! Rule and section references follow Peyton Jones et al., “Practical type inference for
//! arbitrary-rank types” (JFP, 2007).
mod data;
pub mod hir;
pub mod integer;
mod module;
use hir::{Arm, Pattern, Shape};
use hir::{BinOp, Expr, ExprId, ExprKind, Place, Stmt, Type, UnOp};
pub use integer::IntTy;
pub use module::{check_module, Checked, Diagnostic, Session};
use std::collections::{HashMap, HashSet};
use text_size::TextRange;

use Ty::*;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
/// Classifies a type checking failure.
pub enum ErrorKind {
    /// The required and supplied types are incompatible.
    Mismatch,
    /// A field or variant payload of a `copy` declaration fails the structural Copy check
    /// even with the declaration's own type parameters assumed Copy.
    NonCopyField,
    /// A closure captures a value that cannot be copied.
    NonCopyCapture,
    /// Unification would construct an infinite type.
    OccursCheck,
    /// A quantified variable escapes its scope.
    SkolemEscape,
    /// A name is out of scope.
    UnboundVariable,
    /// A nominal type argument contains a quantifier.
    PolymorphicTypeArgument,
    /// A type name is out of scope.
    UnknownType,
    /// An integer type could not be determined.
    AmbiguousInteger,
    /// A function or constructor received the wrong number of arguments.
    ArityMismatch,
    /// An integer literal exceeds its type bounds.
    IntegerOutOfRange,
    /// The expression cannot be checked in this context.
    Unsupported,
    /// An assignment targets a global, an immutable local, or a local captured by a closure.
    NotMutable,
    /// A loop control statement occurs outside a loop.
    BreakOutsideLoop,
    /// Two functions have the same name.
    DuplicateFunction,
    /// Match does not cover all values.
    NonExhaustive,
    /// A record initializer omits a required field.
    MissingField,
    /// A record field name occurs twice.
    DuplicateField,
    /// The selected field name or tuple index does not exist on the receiver.
    UnknownField,
    /// A type or constructor name is already in use.
    DuplicateConstructor,
    /// Recursive type has infinite size.
    RecursiveType,
    /// Binding requires an irrefutable pattern.
    RefutableBinding,
    /// The named method is unavailable for this receiver or call form.
    UnknownMethod,
    /// The receiver type is still unknown when the checker must select a method.
    UnknownReceiver,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Ty {
    Integer(IntTy),
    Bool,
    Unit,
    Meta(usize),
    Rigid(usize),
    Skolem { fresh: usize, binder: usize },
    Named(String, Vec<Ty>),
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
    /// A nominal type with its type arguments.
    Named(String, Vec<Self>),
    /// An ordered tuple of types.
    Tuple(Vec<Self>),
    /// The parameter types and result of a function.
    Arr(Vec<Self>, Box<Self>),
    /// Type parameter identifiers and their quantified body.
    All(Vec<usize>, Box<Self>),
}

impl Infer {
    fn copy_grade(&mut self, ty: &Ty, capture: Option<TextRange>) -> bool {
        let ok = self.zonk(ty).is_copy(&self.bindings.copy, &[], &mut |id| {
            let c = &mut self.constraints[id - self.first_id].1;
            *c = c.or(capture);
            c.is_some()
        });
        if let (false, Some(s)) = (ok, capture) {
            self.capture_error.get_or_insert(s);
        }
        ok
    }

    fn resolved(&self, ty: &Ty) -> Option<InferredType> {
        use InferredType as T;
        Some(match ty {
            Integer(t) => T::Integer(*t),
            Bool => T::Bool,
            Unit => T::Unit,
            Rigid(i) | Skolem { binder: i, .. } => T::Var(*i),
            Meta(id) => return self.resolved(self.solutions[*id - self.first_id].as_ref()?),
            Named(n, ts) => T::Named(
                n.clone(),
                ts.iter().map(|t| self.resolved(t)).collect::<Option<_>>()?,
            ),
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
            Named(n, a) => Named(n.clone(), a.iter().map(|x| x.map(f)).collect()),
            Tuple(a) => Tuple(a.iter().map(|x| x.map(f)).collect()),
            Arr(a, b) => arrow(a.iter().map(|x| x.map(f)).collect(), b.map(f)),
            All(ids, b) => All(ids.clone(), b.map(f).into()),
            t => t.clone(),
        }
    }

    fn subst(&self, replacements: &HashMap<usize, Ty>) -> Ty {
        // An inner forall owns its bound IDs, so substitution leaves those occurrences intact.
        self.map(&mut |t| match t {
            Rigid(id) => replacements.get(id).cloned(),
            All(ids, body) if ids.iter().any(|id| replacements.contains_key(id)) => {
                let mut visible = replacements.clone();
                for id in ids {
                    visible.remove(id);
                }
                Some(All(ids.clone(), body.subst(&visible).into()))
            }
            _ => None,
        })
    }

    fn is_copy(&self, c: &HashSet<String>, p: &[usize], m: &mut impl FnMut(usize) -> bool) -> bool {
        match self {
            Integer(_) | Bool | Unit | Arr(..) => true,
            Tuple(ts) => ts.iter().all(|t| t.is_copy(c, p, m)),
            Named(n, ts) => c.contains(n) && ts.iter().all(|t| t.is_copy(c, p, m)),
            All(_, t) => t.is_copy(c, p, m),
            Rigid(i) => p.contains(i),
            Skolem { .. } => false,
            Meta(i) => m(*i),
        }
    }

    fn contains_forall(&self) -> bool {
        self.any(&mut |t| matches!(t, All(..)))
    }

    fn any(&self, p: &mut impl FnMut(&Ty) -> bool) -> bool {
        p(self)
            || match self {
                Named(_, a) | Tuple(a) => a.iter().any(|x| x.any(p)),
                Arr(a, b) => a.iter().any(|x| x.any(p)) || b.any(p),
                All(_, b) => b.any(p),
                _ => false,
            }
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord)]
enum Numeric {
    #[default]
    None,
    Comparable,
    Integer,
}

#[derive(Clone, Default)]
struct Bindings {
    next_parameter: usize,
    copy: HashSet<String>,
    inline_params: HashMap<String, std::collections::HashSet<usize>>,
    // Global signatures are closed, so they live outside the local inference environment.
    globals: HashMap<String, (Ty, Option<usize>)>,
    data_bounds: HashMap<String, Vec<bool>>,
    constructors: HashMap<String, data::Constructor>,
    methods: HashMap<String, (usize, bool)>,
    ordered: std::collections::HashSet<usize>,
}

impl Bindings {
    fn parameter(&mut self) -> usize {
        let id = self.next_parameter;
        self.next_parameter += 1;
        id
    }
}

#[derive(Clone, Default)]
struct Infer {
    bindings: Bindings,
    targets: HashMap<ExprId, usize>,
    paths: HashMap<ExprId, Vec<usize>>,
    pattern_integers: Vec<(Ty, i128, TextRange)>,
    first_id: usize,
    solutions: Vec<Option<Ty>>,
    env: Vec<(String, Ty, bool)>,
    vars: Vec<(String, usize)>,
    constraints: Vec<(Numeric, Option<TextRange>)>,
    capture_error: Option<TextRange>,
    integers: Vec<(usize, TextRange)>,
    types: Vec<Option<Ty>>,
    recorded: Vec<ExprId>,
    literals: Vec<(ExprId, TextRange, i128)>,
    error: Option<Diagnostic>,
    return_types: Vec<Ty>,
    loops: Vec<bool>,
    diverges: bool,
    captured_bindings: Vec<usize>,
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

    fn bind(&mut self, hir::Bound(id, name): &hir::Bound<String>, ty: Ty, mutable: bool) {
        *self.type_slot(*id) = Some(ty.clone());
        self.env.push((name.clone(), ty, mutable));
    }

    // Consecutive IDs give each variable the same offset in the solution and constraint vectors.
    fn fresh(&mut self) -> usize {
        let id = self.first_id + self.solutions.len();
        self.solutions.push(None);
        self.constraints.push((Numeric::None, None));
        id
    }

    fn meta(&mut self) -> Ty {
        Meta(self.fresh())
    }

    // TODO: cloning and dropping types is about 40% of checking time. Variable lookups clone
    // their type and recording an expression zonks a deep copy. Share types through `Rc` or
    // an arena so lookups and records stop copying.
    fn zonk(&self, t: &Ty) -> Ty {
        t.map(&mut |v| {
            if let Meta(id) = v {
                self.solutions[*id - self.first_id]
                    .as_ref()
                    .map(|s| self.zonk(s))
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
                    if self.bindings.ordered.contains(&i) {
                        self.constraints[n - self.first_id].0 = Numeric::Comparable;
                    }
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
            t = b.subst(&replacements);
        }
        t
    }

    // skolemise (§6.4) follows pr (Fig. 7) under arrow results only, with fresh IDs to avoid capture.
    fn deep(&mut self, t: Ty, sk: &mut Vec<usize>) -> Ty {
        match self.open(t, Some(sk)) {
            Arr(a, b) => arrow(a, self.deep(*b, sk)),
            t => t,
        }
    }

    // Predicative unification rejects forall anywhere in either type, so its verdict is independent of constraint order (§5.7).
    fn unify(&mut self, a: &Ty, b: &Ty) -> Result<(), ErrorKind> {
        let (a, b) = (self.zonk(a), self.zonk(b));
        if a.contains_forall() || b.contains_forall() {
            return Err(ErrorKind::Mismatch);
        }
        if a == b {
            return Ok(());
        }

        match (a, b) {
            (Meta(i), t) | (t, Meta(i)) => {
                if t.any(&mut |x| *x == Meta(i)) {
                    return Err(ErrorKind::OccursCheck);
                }
                self.constrain(&t, self.constraints[i - self.first_id])?;
                self.solutions[i - self.first_id] = Some(t);
                Ok(())
            }
            (Arr(a, b), Arr(c, d)) => {
                self.relate_list(&a, &c, Self::unify)?;
                self.unify(&b, &d)
            }
            (Named(n, a), Named(m, b)) if n == m => self.relate_list(&a, &b, Self::unify),
            (Tuple(a), Tuple(b)) => self.relate_list(&a, &b, Self::unify),
            _ => Err(ErrorKind::Mismatch),
        }
    }

    fn relate_list(
        &mut self,
        a: &[Ty],
        b: &[Ty],
        relate: fn(&mut Self, &Ty, &Ty) -> Result<(), ErrorKind>,
    ) -> Result<(), ErrorKind> {
        if a.len() != b.len() {
            return Err(ErrorKind::Mismatch);
        }
        for (a, b) in a.iter().zip(b) {
            relate(self, a, b)?;
        }
        Ok(())
    }

    // Mutual's unifyFun (§5.4) requires the full argument list because functions have fixed arity.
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

    fn tuple_parts(&mut self, t: Ty, count: usize) -> Result<Vec<Ty>, ErrorKind> {
        if let Tuple(fields) = t {
            if fields.len() != count {
                return Err(ErrorKind::Mismatch);
            }
            return Ok(fields);
        }
        let fields: Vec<_> = (0..count).map(|_| self.meta()).collect();
        self.unify(&t, &Tuple(fields.clone()))?;
        Ok(fields)
    }

    fn escape(&self, sk: &[usize], roots: &[&Ty]) -> Result<(), ErrorKind> {
        if sk.is_empty() {
            return Ok(());
        }
        // Only after checking can a solved variable expose a skolem in a local or a related type (§§6.4, 6.5).
        // A return can also constrain an enclosing result slot. Closed global signatures need no check.
        if self
            .env
            .iter()
            .map(|(_, t, _)| t)
            .chain(&self.return_types)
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

    // subsCheck and subsCheckRho (§6.5) ask whether a value of type a can be used at type b.
    fn sub(&mut self, a: &Ty, b: &Ty) -> Result<(), ErrorKind> {
        let mut sk = Vec::new();
        let target = self.deep(self.zonk(b), &mut sk);
        let source = self.open(self.zonk(a), None);
        match (&source, &target) {
            // The structural tuple rule (§7.4) admits polymorphic fields and compares each covariantly.
            (Tuple(xs), Tuple(ys)) => self.relate_list(xs, ys, Self::sub)?,
            (Arr(xs, x), Arr(ys, y)) => {
                self.relate_list(ys, xs, Self::sub)?;
                self.sub(x, y)?;
            }
            (meta @ Meta(_), tuple @ Tuple(fields)) | (tuple @ Tuple(fields), meta @ Meta(_)) => {
                if tuple.any(&mut |t| t == meta) {
                    return Err(ErrorKind::OccursCheck);
                }
                self.tuple_parts(meta.clone(), fields.len())?;
                self.sub(&source, &target)?;
            }
            (meta @ Meta(_), arr @ Arr(args, _)) | (arr @ Arr(args, _), meta @ Meta(_)) => {
                if arr.any(&mut |t| t == meta) {
                    return Err(ErrorKind::OccursCheck);
                }
                self.parts(meta.clone(), args.len())?;
                self.sub(&source, &target)?;
            }
            _ => self.unify(&source, &target)?,
        }
        self.escape(&sk, &[a, b])
    }

    // checkSigma and tcRho in Check mode (§§6.1, 6.4) give the expression its expected type.
    fn check_inner(&mut self, e: &Expr, t: &Ty) -> Result<(), ErrorKind> {
        let mut sk = Vec::new();
        let target = self.deep(self.zonk(t), &mut sk);
        match &e.kind {
            ExprKind::Match(x, arms) => {
                self.match_expr(x, arms, e.span, Some(target))?;
            }
            ExprKind::Make(shape, args) => {
                self.product(shape, args, Some(&target))?;
            }
            ExprKind::Lam { params, .. } => {
                let (args, res) = self.parts(target, params.len())?;
                self.lambda(e, Some((args, res)))?;
            }
            ExprKind::Block(stmts, tail) => {
                self.block(stmts, tail.as_deref(), Some(&target))?;
            }
            ExprKind::If(c, a, Some(b)) => {
                self.check(c, &Bool)?;
                let before = self.diverges;
                self.check(a, &target)?;
                let left = std::mem::replace(&mut self.diverges, before);
                self.check(b, &target)?;
                self.diverges &= left;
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
            ExprKind::Var(n) if n.contains("::") => {
                let &(target, _) = self
                    .bindings
                    .methods
                    .get(n)
                    .ok_or(ErrorKind::UnknownMethod)?;
                self.targets.insert(e.id, target);
                self.bindings.globals[n].0.clone()
            }
            ExprKind::Var(n) => {
                if let Some((_, ty, _)) = self.env.iter().rev().find(|(k, _, _)| k == n) {
                    ty.clone()
                } else {
                    let (ty, target) = self
                        .bindings
                        .globals
                        .get(n)
                        .ok_or(ErrorKind::UnboundVariable)?;
                    if let Some(index) = target {
                        self.targets.insert(e.id, *index);
                    }
                    ty.clone()
                }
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
            ExprKind::Make(shape, args) => self.product(shape, args, None)?,
            ExprKind::Field(x, field) => {
                let ty = self.infer(x)?;
                let (i, t) = self.field(&ty, field)?;
                self.paths.insert(e.id, vec![i]);
                t
            }
            ExprKind::Method(method, args, span) => {
                let receiver = self.infer(&args[0])?;
                let name = match self.zonk(&receiver) {
                    Named(n, _) => format!("{n}::{method}"),
                    Meta(_) => return self.fail(ErrorKind::UnknownReceiver, args[0].span),
                    _ => return self.fail(ErrorKind::UnknownMethod, *span),
                };
                let Some(&(target, true)) = self.bindings.methods.get(&name) else {
                    return self.fail(ErrorKind::UnknownMethod, *span);
                };
                self.targets.insert(e.id, target);
                let sig = self.open(self.bindings.globals[&name].0.clone(), None);
                let (params, result) = self.parts(sig, args.len())?;
                self.sub(&receiver, &params[0])?;
                for (a, t) in args[1..].iter().zip(&params[1..]) {
                    self.check(a, t)?;
                }
                result
            }
            ExprKind::Match(x, arms) => self.match_expr(x, arms, e.span, None)?,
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
            ExprKind::Lam { .. } => self.lambda(e, None)?,
            ExprKind::Block(stmts, tail) => self.block(stmts, tail.as_deref(), None)?,
            ExprKind::If(cond, yes, no) => {
                self.check(cond, &Bool)?;
                let before = self.diverges;
                if let Some(no) = no {
                    // Both branches start from the divergence state after the condition.
                    let yes_ty = self.infer_sigma(yes)?;
                    let left = std::mem::replace(&mut self.diverges, before);
                    let no_ty = self.infer_sigma(no)?;
                    let right = self.diverges;
                    self.diverges = left && right;
                    self.join(vec![(yes_ty, left, yes.span), (no_ty, right, no.span)])?
                } else {
                    self.check(yes, &Unit)?;
                    self.diverges = before;
                    Unit
                }
            }
            ExprKind::Loop(body) => {
                self.loops.push(false);
                let result = self.check(body, &Unit);
                let breaks = self.loops.pop().unwrap();
                result?;
                self.diverges = !breaks;
                if breaks {
                    Unit
                } else {
                    self.meta()
                }
            }
            ExprKind::Break | ExprKind::Continue => {
                let breaks = self.loops.last_mut().ok_or(ErrorKind::BreakOutsideLoop)?;
                *breaks |= !self.diverges && matches!(e.kind, ExprKind::Break);
                self.diverges = true;
                self.meta()
            }
            ExprKind::Return(value) => {
                self.returned = true;
                let result = self
                    .return_types
                    .last()
                    .cloned()
                    .ok_or(ErrorKind::Unsupported)?;
                if let Some(value) = value {
                    self.check(value, &result)?;
                } else {
                    self.sub(&Unit, &result)?;
                }
                self.diverges = true;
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
                        self.constrain(&ty, (Numeric::Comparable, None))?;
                        ty
                    }
                    BinOp::Logic(_) => Bool,
                    BinOp::Arith(_) => self.integer(e.span),
                };
                self.check(a, &ty)?;
                let before_rhs = self.diverges;
                self.check(b, &ty)?;
                if matches!(op, BinOp::Logic(_)) {
                    self.diverges = before_rhs;
                }
                if matches!(op, BinOp::Cmp(_)) {
                    Bool
                } else {
                    ty
                }
            }
        };
        Ok(self.zonk(&t))
    }
}

fn tuple_text(
    args: &[Ty],
    names: &mut HashMap<usize, String>,
    ordered: &std::collections::HashSet<usize>,
) -> String {
    let items = args
        .iter()
        .map(|t| render(t, 0, names, ordered))
        .collect::<Vec<_>>()
        .join(", ");
    if args.len() == 1 {
        format!("({items},)")
    } else {
        format!("({items})")
    }
}

fn render(
    t: &Ty,
    prec: u8,
    names: &mut HashMap<usize, String>,
    ordered: &std::collections::HashSet<usize>,
) -> String {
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
        Named(n, items) => {
            let args = items
                .iter()
                .map(|t| render(t, 0, names, ordered))
                .collect::<Vec<_>>();
            (
                if args.is_empty() {
                    n.clone()
                } else {
                    format!("{n}<{}>", args.join(", "))
                },
                3,
            )
        }
        Tuple(items) => (tuple_text(items, names, ordered), 3),
        Arr(args, b) => {
            let domain = match args.as_slice() {
                [arg @ (Tuple(_) | Unit)] => format!("({})", render(arg, 2, names, ordered)),
                [arg] => render(arg, 2, names, ordered),
                args => tuple_text(args, names, ordered),
            };
            (format!("{domain} -> {}", render(b, 1, names, ordered)), 1)
        }
        All(ids, b) => {
            let body = render(b, 0, names, ordered);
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
                    render(&Rigid(*i), 0, names, ordered);
                    order.push(*i)
                }
            }
            (
                format!(
                    "forall {}. {}",
                    order
                        .iter()
                        .map(|i| if ordered.contains(i) {
                            format!("{}: Ord", names[i])
                        } else {
                            names[i].clone()
                        })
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
            Type::Apply(n, span, args) => self.nominal(n, *span, args)?,
            Type::Name(n, span)
                if self.bound_type(n).is_none() && self.bindings.data_bounds.contains_key(n) =>
            {
                self.nominal(n, *span, &[])?
            }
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
                let id = self.bindings.parameter();
                self.vars.push((n.clone(), id));
                id
            })
            .collect()
    }

    // An integer metavariable needs a concrete width and signedness by the end of checking.
    fn integer(&mut self, span: TextRange) -> Ty {
        let id = self.fresh();
        self.constraints[id - self.first_id].0 = Numeric::Integer;
        self.integers.push((id, span));
        Meta(id)
    }

    fn constrain(
        &mut self,
        t: &Ty,
        (n, cap): (Numeric, Option<TextRange>),
    ) -> Result<(), ErrorKind> {
        if let Meta(id) = t {
            let (cur, c) = &mut self.constraints[*id - self.first_id];
            *cur = (*cur).max(n);
            *c = c.or(cap);
            return Ok(());
        }
        if cap.is_some() {
            self.copy_grade(t, cap);
        }
        match (n, t) {
            (Numeric::None, _) | (_, Integer(_)) | (Numeric::Comparable, Bool | Unit) => Ok(()),
            (Numeric::Comparable, Rigid(i) | Skolem { binder: i, .. })
                if self.bindings.ordered.contains(i) =>
            {
                Ok(())
            }
            _ => Err(ErrorKind::Mismatch),
        }
    }

    fn check(&mut self, e: &Expr, t: &Ty) -> Result<(), ErrorKind> {
        self.check_inner(e, t)
            .inspect(|()| {
                self.type_slot(e.id).get_or_insert_with(|| t.clone());
            })
            .inspect_err(|kind| self.blame(*kind, e.span))
    }

    fn infer(&mut self, e: &Expr) -> Result<Ty, ErrorKind> {
        let ty = self.infer_sigma(e)?;
        let ty = self.open(ty, None);
        *self.type_slot(e.id) = Some(ty.clone());
        Ok(ty)
    }

    // inferSigma (§5.5) without quantify preserves declared schemes without generalizing local bindings.
    fn infer_sigma(&mut self, e: &Expr) -> Result<Ty, ErrorKind> {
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
            .inspect_err(|kind| self.blame(*kind, e.span))
    }

    // Joins `if` and `match` branches in inference mode (§7.1). The result is a polytype only
    // when every branch has a top level `forall`. Otherwise all branches are instantiated.
    // Either way every branch must be equivalent to the first under `sub` in both directions,
    // so the verdict does not depend on branch order. A diverged branch whose type is an
    // unconstrained meta is skipped. A constrained one, such as an integer literal, still joins.
    pub(crate) fn join(
        &mut self,
        mut branches: Vec<(Ty, bool, TextRange)>,
    ) -> Result<Ty, ErrorKind> {
        branches.retain(|(t, diverges, _)| {
            !(*diverges
                && matches!(self.zonk(t), Meta(i) if self.constraints[i - self.first_id].0 == Numeric::None))
        });
        let poly = branches.iter().all(|(t, _, _)| matches!(t, All(..)));
        let mut branches = branches.into_iter();
        let Some((first, _, _)) = branches.next() else {
            return Ok(self.meta());
        };
        let first = if poly { first } else { self.open(first, None) };
        for (t, _, span) in branches {
            let t = if poly { t } else { self.open(t, None) };
            self.sub(&t, &first)
                .and_then(|()| self.sub(&first, &t))
                .inspect_err(|kind| self.blame(*kind, span))?;
        }
        Ok(first)
    }

    // Keeps the first diagnostic, which comes from the innermost failing expression.
    fn blame(&mut self, kind: ErrorKind, span: TextRange) {
        self.error
            .get_or_insert_with(|| module::diagnostic(kind, span));
    }

    fn lambda(&mut self, e: &Expr, expected: Option<(Vec<Ty>, Ty)>) -> Result<Ty, ErrorKind> {
        let ExprKind::Lam {
            params,
            captures,
            body,
        } = &e.kind
        else {
            unreachable!()
        };
        let start = self.env.len();
        let (args, expected) = expected.unzip();
        let res = expected.clone().unwrap_or_else(|| self.meta());
        self.return_types.push(res.clone());
        let loops = std::mem::take(&mut self.loops);
        let returned = std::mem::take(&mut self.returned);
        let diverges = std::mem::take(&mut self.diverges);
        let captured_bindings = std::mem::replace(
            &mut self.captured_bindings,
            captures
                .iter()
                .filter_map(|n| self.env.iter().rposition(|(k, _, _)| k == n))
                .collect(),
        );
        let result = (|| {
            let cx = &mut *self;
            let mut args = args.unwrap_or_default().into_iter();
            for (i, (n, ann)) in params.iter().enumerate() {
                let ty = match (
                    args.next(),
                    ann.as_ref().map(|a| cx.resolve(a)).transpose()?,
                ) {
                    (Some(arg), Some(ann)) => {
                        cx.sub(&arg, &ann)?;
                        ann
                    }
                    (arg, ann) => ann.or(arg).unwrap_or_else(|| cx.meta()),
                };
                cx.bind(&hir::Bound(ExprId(params.0 .0 + i), n.clone()), ty, false);
            }
            for i in cx.captured_bindings.clone() {
                cx.copy_grade(&cx.env[i].1.clone(), Some(e.span));
            }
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
        let param_tys = self.env.drain(start..).map(|(_, t, _)| t).collect();
        self.captured_bindings = captured_bindings;
        self.diverges = diverges;
        self.returned = returned;
        self.return_types.pop();
        self.loops = loops;
        result.map(|r| arrow(param_tys, r))
    }

    fn block(
        &mut self,
        stmts: &[Stmt],
        tail: Option<&Expr>,
        expected: Option<&Ty>,
    ) -> Result<Ty, ErrorKind> {
        let start = self.env.len();
        let result = self.block_contents(stmts, tail, expected);
        self.env.truncate(start);
        result
    }

    fn block_contents(
        &mut self,
        stmts: &[Stmt],
        tail: Option<&Expr>,
        expected: Option<&Ty>,
    ) -> Result<Ty, ErrorKind> {
        for stmt in stmts {
            match stmt {
                Stmt::Bind(n, mutable, e) => {
                    // A `mut` slot is polymorphic only when its type is written down.
                    // `mut x = (e : T)` gives the slot type T, the same as declaring `mut x: T` and assigning e.
                    // Any other initializer is instantiated, so all uses share one monotype.
                    let ty = if *mutable && !matches!(e.kind, ExprKind::Ann(..)) {
                        self.infer(e)?
                    } else {
                        self.infer_sigma(e)?
                    };
                    self.bind(n, ty, *mutable);
                }
                Stmt::Destructure(p, span, v) => {
                    let ty = self.infer(v)?;
                    self.pattern(p, &ty, *span)?;
                    if self.witness(&[ty], vec![vec![p.clone()]]).is_some() {
                        return self.fail(ErrorKind::RefutableBinding, *span);
                    }
                }
                Stmt::Declare(n, annotation) => {
                    let ty = self.resolve(annotation)?;
                    self.bind(n, ty, true);
                }
                Stmt::Store(
                    Place::Var {
                        name: n,
                        span,
                        fields,
                        id,
                    },
                    value,
                ) => {
                    let index = self
                        .env
                        .iter()
                        .rposition(|(k, _, _)| k == n)
                        .ok_or_else(|| {
                            let kind = if self.bindings.globals.contains_key(n) {
                                ErrorKind::NotMutable
                            } else {
                                ErrorKind::UnboundVariable
                            };
                            self.error = Some(module::diagnostic(kind, *span));
                            kind
                        })?;
                    let captured = self.captured_bindings.contains(&index);
                    if captured || !self.env[index].2 {
                        let mut diagnostic = module::diagnostic(ErrorKind::NotMutable, *span);
                        if captured {
                            diagnostic.help =
                                Some("closures capture by value; return the new value instead");
                        }
                        self.error = Some(diagnostic);
                        return Err(ErrorKind::NotMutable);
                    }
                    let mut ty = self.env[index].1.clone();
                    let mut path = Vec::new();
                    for field in fields {
                        let (i, t) = self
                            .field(&ty, field)
                            .inspect_err(|k| self.error = Some(module::diagnostic(*k, *span)))?;
                        path.push(i);
                        ty = t;
                    }
                    if !path.is_empty() {
                        self.paths.insert(*id, path);
                    }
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
            (Some(e), None) => self.infer_sigma(e),
            (None, _) if self.diverges => Ok(self.meta()),
            (None, Some(t)) => {
                self.sub(&Unit, t)?;
                Ok(Unit)
            }
            (None, None) => Ok(Unit),
        }
    }
}
