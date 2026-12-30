//! Type and ownership-grade inference for Mutual modules.
//!
//! Use [`check_module`] for a complete module or [`Session`] to check successive fragments.
//!
//! # Polymorphism and Ownership Grades
//!
//! Arbitrary-rank polymorphism and structural grades ([`Grade`]) interact under these rules:
//! - Polymorphism comes only from annotations. Local bindings never acquire new quantifiers
//!   through inference. An immutable local keeps any declared `forall` in its initializer's type.
//! - A `mut` binding inferred from an initializer shares one instantiation across all uses.
//!   An explicit declaration or an annotated initializer keeps its annotated type.
//! - Instantiation is predicative. Type variables take only monotypes, which contain no
//!   `forall`. The same holds for nominal type arguments, including the argument of `Box`.
//! - In inference mode, `if` and `match` stay polymorphic only when every branch is.
//!   Mixed branches are instantiated and joined as monotypes.
//! - Grades are ordered [`Grade::Copy`] < [`Grade::Affine`] < [`Grade::Linear`], defaulting to
//!   `Affine`. Primitives and functions (`->`) are `Copy`, so higher-order functions may be
//!   called repeatedly; tuples and nominal types propagate the maximum grade of their arguments.
//! - Function, `forall`, and `impl` type parameters are unrestricted (`<= Affine`): they never
//!   assume `Copy` and reject linear arguments with [`ErrorKind::LinearTypeArgument`]. Nominal
//!   data parameters (including `Box` via `box`/`unbox`) accept `Linear` arguments.
//! - Shared views are `Copy`, exclusive views are `Affine`. Both are excluded from ordinary data
//!   and user-defined type arguments. Tuples may hold views.
//! - Closure captures exclude views and impose a deferred `Copy` constraint on the captured type and report
//!   [`ErrorKind::NonCopyCapture`] only when the module has no other type errors, keeping pure
//!   type verdicts independent of ownership.
//!
//! Rule and section references follow Peyton Jones et al., “Practical type inference for
//! arbitrary-rank types” (JFP, 2007).
//!
//! ```
//! use infer::{check_module, hir::*, Grade};
//! use text_size::TextRange;
//!
//! let span = TextRange::default();
//! let module = Module {
//!     data: vec![Data {
//!         name: "Tx".into(),
//!         span,
//!         grade: Grade::Linear,
//!         params: vec![],
//!         ord: vec![],
//!         constructors: vec![(Shape::Record("Tx".into(), vec![]), vec![])],
//!     }],
//!     functions: vec![Function {
//!         name_span: span,
//!         name: "open".into(),
//!         public: false,
//!         type_params: vec![],
//!         ord: vec![],
//!         receiver: None,
//!         params: Bound(ExprId(0), vec![]),
//!         result: Some(Type::Name("Tx".into(), span)),
//!         body: Expr {
//!             id: ExprId(1),
//!             span,
//!             kind: ExprKind::Make(Shape::Record("Tx".into(), vec![]), vec![]),
//!         },
//!     }],
//! };
//! let checked = check_module(&module).unwrap();
//! assert_eq!(checked.grade(ExprId(1)), Grade::Linear);
//! assert_eq!(checked.signature("open"), Some("() -> Tx"));
//! ```
mod data;
pub mod hir;
pub mod integer;
mod module;
/// Access mode of a view.
pub use hir::Mode;
use hir::{Arm, Pattern, Receiver, Shape};
use hir::{BinOp, Expr, ExprId, ExprKind, Stmt, Type, UnOp};
pub use integer::IntTy;
pub use module::{check_module, Checked, Diagnostic, Referent, Session};
use std::collections::HashMap;
use text_size::TextRange;

use Ty::*;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
/// Classifies a type checking failure.
pub enum ErrorKind {
    /// The required and supplied types are incompatible.
    Mismatch,
    /// A loop source could not be resolved to an array or array view.
    NotIterable,
    /// A field or variant payload of a `copy` declaration fails the structural Copy check
    /// even with the declaration's own type parameters assumed Copy.
    NonCopyField,
    /// A non-generic declaration mentions a linear type (including inside `forall` or `->`)
    /// without declaring itself `linear`. Generic `Affine` declarations instead propagate
    /// linearity from their arguments or promote their base grade when a field is always linear.
    LinearField,
    /// A linear type was supplied to an unrestricted function, `forall`, or `impl` type parameter.
    /// When the parameter has a source declaration, [`Diagnostic::related`] points to it.
    LinearTypeArgument,
    /// A closure captures a view or a value whose type is not [`Grade::Copy`]. Reported after type checking
    /// succeeds so type errors take precedence over deferred capture bounds.
    NonCopyCapture,
    /// An exclusive reborrow would exceed the permission of its shared parent.
    SharedReborrow,
    /// Unification would construct an infinite type.
    OccursCheck,
    /// A quantified variable escapes its scope.
    SkolemEscape,
    /// A name is out of scope.
    UnboundVariable,
    /// A view occurs in a type that excludes views, or has an invalid referent.
    InvalidView,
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
    /// A view requires a place with an owner.
    BorrowedTemporary,
    /// A loop control statement occurs outside a loop.
    BreakOutsideLoop,
    /// Two functions have the same name.
    DuplicateFunction,
    /// Match does not cover all values.
    NonExhaustive,
    /// A record initializer or pattern omits a declared field.
    MissingField,
    /// A record initializer or pattern names the same field twice.
    DuplicateField,
    /// A field name or tuple index does not exist on the target type.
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
    Ref(Mode, Box<Ty>),
    Integer(IntTy),
    Bool,
    Unit,
    Meta(usize),
    Rigid(usize),
    Skolem { fresh: usize, binder: usize },
    Named(String, Vec<Ty>),
    Tuple(Vec<Ty>),
    Array { element: Box<Ty>, len: usize },
    Arr(Vec<Ty>, Box<Ty>),
    All(Vec<usize>, Box<Ty>),
}

/// Implicit conversion at a field base, method receiver, or call argument.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Adjustment {
    /// Use the referent as the receiver or field base.
    Deref,
    /// Borrow an owned receiver place.
    Borrow(Mode),
    /// Borrow the referent again in the requested mode.
    Reborrow(Mode),
}

/// A resolved expression type with lexical type variables.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InferredType {
    /// A view and its referent type.
    Ref(Mode, Box<Self>),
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
    /// A fixed-length homogeneous array.
    Array {
        /// Type of each element.
        element: Box<Self>,
        /// Number of elements.
        len: usize,
    },
    /// The parameter types and result of a function.
    Arr(Vec<Self>, Box<Self>),
    /// Type parameter identifiers and their quantified body.
    All(Vec<usize>, Box<Self>),
}

impl Infer {
    fn grade(&self, ty: &Ty) -> Grade {
        ty.grade(&self.bindings, &mut |id| {
            let index = id - self.first_id;
            self.solutions[index]
                .as_ref()
                .map_or_else(|| self.constraints[index].meta_grade(), |t| self.grade(t))
        })
    }

    fn resolved(&self, ty: &Ty) -> Option<InferredType> {
        use InferredType as T;
        Some(match ty {
            Ref(m, t) => T::Ref(*m, self.resolved(t)?.into()),
            Integer(t) => T::Integer(*t),
            Bool => T::Bool,
            Unit => T::Unit,
            Rigid(i) | Skolem { binder: i, .. } => T::Var(*i),
            Meta(id) => return self.resolved(self.solutions[*id - self.first_id].as_ref()?),
            Named(n, ts) => T::Named(
                n.clone(),
                ts.iter().map(|t| self.resolved(t)).collect::<Option<_>>()?,
            ),
            Array { element, len } => T::Array {
                element: self.resolved(element)?.into(),
                len: *len,
            },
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
            Ref(m, t) => Ref(*m, t.map(f).into()),
            Named(n, a) => Named(n.clone(), a.iter().map(|x| x.map(f)).collect()),
            Array { element, len } => Array {
                element: element.map(f).into(),
                len: *len,
            },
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

    fn grade(&self, bindings: &Bindings, meta: &mut impl FnMut(usize) -> Grade) -> Grade {
        let (base, args) = match self {
            Ref(Mode::Mut, _) => return Grade::Affine,
            Ref(Mode::Shared, _) | Integer(_) | Bool | Unit | Arr(..) => return Grade::Copy,
            Array { element, .. } => return element.grade(bindings, meta),
            Tuple(ts) => (Grade::Copy, ts),
            Named(n, ts) => (bindings.data[n].0, ts),
            // Source forall binders already have their unrestricted bound in the context.
            All(_, t) => return t.grade(bindings, meta),
            Rigid(i) | Skolem { binder: i, .. } => return bindings.parameters[*i].usage,
            Meta(i) => return meta(*i),
        };
        args.iter()
            .fold(base, |g, t| g.max(t.grade(bindings, meta)))
    }

    fn holds_view(&self) -> bool {
        match self {
            Ref(..) => true,
            Tuple(ts) => ts.iter().any(Self::holds_view),
            All(_, body) => body.holds_view(),
            _ => false,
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
                Array { element: b, .. } | Ref(_, b) | All(_, b) => b.any(p),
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

/// Ownership grade of a value, ordered `Copy < Affine < Linear`.
///
/// Composite types take the [`Ord::max`] of their base grade and structural type arguments,
/// while usage bounds compare with `<=`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
pub enum Grade {
    /// May be copied implicitly and discarded at any point.
    Copy,
    /// Moves on value use and may be implicitly dropped at scope exit (the default nominal grade).
    #[default]
    Affine,
    /// Moves on value use and must be consumed on every normal execution path without implicit drop.
    Linear,
}

/// Product constraint on a type binder or meta.
/// `Comparable` caps usage at `Affine` so operators never consume linear operands, without implying
/// `Copy`. Recording `capture_site` makes an unsolved meta grade as `Copy` without rejecting it early.
#[derive(Clone, Copy)]
struct Constraint {
    numeric: Numeric,
    view_free: bool,
    // A referent meta may resolve to a tuple of views, but never directly to a view.
    referent: bool,
    /// The highest grade the binder or meta may be instantiated with.
    usage: Grade,
    /// The source binder that bounded `usage`, for diagnostics.
    param_site: Option<TextRange>,
    /// The closure capture that requires `Copy`, for diagnostics.
    capture_site: Option<TextRange>,
}

impl Constraint {
    const ANY: Self = Self {
        numeric: Numeric::None,
        view_free: false,
        referent: false,
        usage: Grade::Linear,
        param_site: None,
        capture_site: None,
    };
    const VIEW_FREE: Self = Self {
        view_free: true,
        ..Self::ANY
    };
    const UNRESTRICTED: Self = Self {
        usage: Grade::Affine,
        ..Self::ANY
    };
    const COMPARABLE: Self = Self {
        numeric: Numeric::Comparable,
        ..Self::UNRESTRICTED
    };

    fn meta_grade(self) -> Grade {
        self.capture_site
            .map_or(self.usage.min(Grade::Affine), |_| Grade::Copy)
    }

    fn narrow(&mut self, c: Self) -> Grade {
        self.referent |= c.referent;
        self.view_free |= c.view_free;
        self.numeric = self.numeric.max(c.numeric);
        self.usage = self.usage.min(c.usage);
        self.param_site = self.param_site.or(c.param_site);
        self.capture_site = self.capture_site.or(c.capture_site);
        self.meta_grade()
    }
}

#[derive(Clone, Default)]
struct Bindings {
    parameters: Vec<Constraint>,
    data: HashMap<String, (Grade, Vec<bool>)>,
    inline_params: HashMap<String, std::collections::HashSet<usize>>,
    // Global signatures are closed, so they live outside the local inference environment.
    globals: HashMap<String, (Ty, Option<usize>)>,
    constructors: HashMap<String, data::Constructor>,
    methods: HashMap<String, (usize, Option<Receiver>)>,
}

impl Bindings {
    fn parameter(&mut self, bound: Constraint) -> usize {
        let id = self.parameters.len();
        self.parameters.push(bound);
        id
    }
}

#[derive(Clone, Copy)]
enum Operation {
    Loop { id: ExprId },
    Index { id: ExprId, base: ExprId },
    Len { id: ExprId, base: ExprId },
    Deref,
}

#[derive(Clone)]
struct Projection {
    base: Ty,
    span: TextRange,
}

#[derive(Clone, Copy)]
struct RootError {
    kind: ErrorKind,
    span: TextRange,
    captured: bool,
}

#[derive(Clone)]
struct Reborrow {
    id: ExprId,
    source: Ty,
    param: Ty,
    span: TextRange,
}

#[derive(Clone)]
enum Obligation {
    Type {
        operation: Operation,
        source: Ty,
        result: Option<Ty>,
        span: TextRange,
        subject: String,
    },
    Access {
        projections: Vec<Projection>,
        mode: Mode,
        shared_error: ErrorKind,
        root_error: Option<RootError>,
    },
}

#[derive(Clone, Default)]
struct Infer {
    pending: Vec<Obligation>,
    unannotated_params: Vec<usize>,
    bindings: Bindings,
    targets: HashMap<ExprId, usize>,
    reborrows: Vec<Reborrow>,
    reborrow_types: Vec<(ExprId, Ty)>,
    adjustments: HashMap<ExprId, Adjustment>,
    array_lengths: HashMap<ExprId, usize>,
    fields: HashMap<ExprId, usize>,
    print_by_value: HashMap<ExprId, bool>,
    pattern_integers: Vec<(Ty, i128, TextRange)>,
    first_id: usize,
    solutions: Vec<Option<Ty>>,
    env: Vec<(String, Ty, bool)>,
    vars: Vec<(String, usize)>,
    constraints: Vec<Constraint>,
    capture_error: Option<TextRange>,
    linear_argument_site: Option<TextRange>,
    integers: Vec<(usize, TextRange)>,
    index_defaults: Vec<usize>,
    types: Vec<Option<Ty>>,
    recorded: Vec<ExprId>,
    #[cfg(debug_assertions)]
    fragment_start: usize,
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
        #[cfg(debug_assertions)]
        debug_assert!(
            id.0 >= self.fragment_start,
            "ExprId reused across fragments"
        );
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

    fn binding(&self, name: &str) -> Option<usize> {
        self.env.iter().rposition(|(k, _, _)| k == name)
    }

    // Consecutive IDs give each variable the same offset in the solution and constraint vectors.
    fn fresh(&mut self) -> usize {
        let id = self.first_id + self.solutions.len();
        self.solutions.push(None);
        self.constraints.push(Constraint::ANY);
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
                    self.constraints[n - self.first_id] = self.bindings.parameters[i];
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
                debug_assert!(
                    self.solutions[i - self.first_id].is_none(),
                    "meta already solved"
                );
                self.solutions[i - self.first_id] = Some(t);
                Ok(())
            }
            (Arr(a, b), Arr(c, d)) => {
                self.relate_list(&a, &c, Self::unify)?;
                self.unify(&b, &d)
            }
            (Ref(m, a), Ref(n, b)) if m == n => self.unify(&a, &b),
            (Named(n, a), Named(m, b)) if n == m => self.relate_list(&a, &b, Self::unify),
            (Array { element: a, len: n }, Array { element: b, len: m }) if n == m => {
                self.unify(&a, &b)
            }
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

    fn escape(&mut self, sk: &[usize], roots: &[&Ty]) -> Result<(), ErrorKind> {
        if sk.is_empty() {
            return Ok(());
        }
        // A pending call can connect a local skolem to an outer monotype.
        let mut local_skolem = |t: &Ty| matches!(t, Skolem { fresh, .. } if sk.contains(fresh));
        while let Some(i) = self.reborrows.iter().position(|arg| {
            self.zonk(&arg.source).any(&mut local_skolem)
                || self.zonk(&arg.param).any(&mut local_skolem)
        }) {
            let arg = self.reborrows.remove(i);
            self.reborrow(arg, false)?;
        }
        // Only after checking can a solved variable expose a skolem in a local or a related type (§§6.4, 6.5).
        // A return can also constrain an enclosing result slot. Closed global signatures need no check.
        if self
            .env
            .iter()
            .map(|(_, t, _)| t)
            .chain(&self.return_types)
            .chain(roots.iter().copied())
            .any(|t| self.zonk(t).any(&mut local_skolem))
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
        let first_skolem = self.first_id + self.solutions.len();
        let target = self.deep(self.zonk(t), &mut sk);
        match &e.kind {
            ExprKind::Match(x, arms) => {
                self.match_expr(x, arms, e.span, Some(target))?;
            }
            ExprKind::Make(shape, args) => {
                self.product(shape, args, Some(&target), e.span)?;
            }
            ExprKind::Lam { params, .. } => {
                let (args, res) = self.parts(target, params.len())?;
                self.lambda(e, Some((args, res)))?;
            }
            ExprKind::Block(stmts, tail) => {
                self.block(stmts, tail.as_deref(), Some((&target, e.span)))?;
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
                let result = self
                    .sub(&src, &target)
                    .and_then(|()| self.escape(&sk, &[t]));
                return result.map_err(|kind| match kind {
                    ErrorKind::SkolemEscape if matches!(src, Meta(_)) => self
                        .parameter_error(e, &src, t, first_skolem)
                        .unwrap_or(kind),
                    ErrorKind::Mismatch => self.type_mismatch(e.span, &src, t),
                    _ => kind,
                });
            }
        }
        self.escape(&sk, &[t])
    }

    fn parameter_error(
        &mut self,
        e: &Expr,
        src: &Ty,
        target: &Ty,
        first_skolem: usize,
    ) -> Option<ErrorKind> {
        let name = variable_name(e)?;
        let binding = self.binding(name)?;
        let mut escapes = |ty: &Ty| matches!(ty, Skolem { fresh, .. } if *fresh >= first_skolem);
        if !self.unannotated_params.contains(&binding) || !self.zonk(src).any(&mut escapes) {
            return None;
        }
        let expected = self.type_text(&self.zonk(target));
        Some(self.describe_error(
            ErrorKind::SkolemEscape, e.span,
            format!("parameter `{name}` is used at polymorphic type `{expected}`, but an unannotated lambda parameter has a monotype"),
            Some("annotate the parameter with that type, for example `(t : T) -> ...`, or annotate the whole lambda"),
        ))
    }

    fn reference(&mut self, mode: Mode, ty: Ty) -> Result<Ty, ErrorKind> {
        if ty.contains_forall() {
            return Err(ErrorKind::InvalidView);
        }
        self.constrain(
            &ty,
            Constraint {
                referent: true,
                ..Constraint::ANY
            },
        )?;
        Ok(Ref(mode, ty.into()))
    }

    fn require_place(
        &mut self,
        e: &Expr,
        mode: Mode,
        shared_error: ErrorKind,
        borrow_span: Option<TextRange>,
    ) -> Result<(), ErrorKind> {
        self.check_access(e, mode, shared_error, borrow_span, true)
    }

    fn check_access(
        &mut self,
        mut e: &Expr,
        mode: Mode,
        shared_error: ErrorKind,
        borrow_span: Option<TextRange>,
        needs_place: bool,
    ) -> Result<(), ErrorKind> {
        let mut projections = Vec::new();
        // The binding may be out of scope when we learn whether a view grants access.
        let root_error = loop {
            e = e.unannotated();
            match &e.kind {
                ExprKind::Deref(x) | ExprKind::Field(x, _) | ExprKind::Index { base: x, .. } => {
                    let base = self.types[x.id.0].clone().unwrap();
                    if mode == Mode::Mut && matches!(self.zonk(&base), Meta(_)) {
                        let inner = match &e.kind {
                            ExprKind::Deref(_) => self.types[e.id.0].clone(),
                            _ => self.shared_referent(&self.zonk(&base)).map(|inner| *inner),
                        };
                        if let Some(inner) = inner {
                            let view = self.reference(mode, inner)?;
                            self.unify(&base, &view)?;
                        }
                    }
                    if matches!(base, Meta(_) | Ref(..)) {
                        projections.push(Projection { base, span: e.span });
                    }
                    e = x;
                }
                _ if !needs_place => break None,
                ExprKind::Var(n) => {
                    let binding = self.binding(n);
                    let captured = binding.is_some_and(|i| self.captured_bindings.contains(&i));
                    if binding.is_some_and(|i| mode == Mode::Shared || self.env[i].2 && !captured) {
                        break None;
                    }
                    break Some(RootError {
                        kind: ErrorKind::NotMutable,
                        span: e.span,
                        captured,
                    });
                }
                _ => {
                    break Some(RootError {
                        kind: if borrow_span.is_some() {
                            ErrorKind::BorrowedTemporary
                        } else {
                            ErrorKind::NotMutable
                        },
                        span: borrow_span.unwrap_or(e.span),
                        captured: false,
                    })
                }
            }
        };
        self.resolve_obligation(Obligation::Access {
            projections,
            mode,
            shared_error,
            root_error,
        })
        .map(|_| ())
    }

    fn arguments(&mut self, xs: &[Expr], params: &[Ty]) -> Result<(), ErrorKind> {
        let mut args = Vec::with_capacity(xs.len());
        for (x, param) in xs.iter().zip(params) {
            let binding = match (&x.kind, &x.unannotated().kind) {
                (ExprKind::Ann(..), ExprKind::Var(_)) => Some(self.infer(x)?),
                (ExprKind::Var(n), _) => self.binding(n).map(|i| self.zonk(&self.env[i].1)),
                _ => None,
            };
            args.push((x, param, binding));
        }
        if args.iter().any(|(_, _, ty)| matches!(ty, Some(Ref(..)))) {
            // First collect ordinary type evidence, then select the common reborrow mode.
            // Unannotated lambdas need that mode in their contextual parameter types.
            args.sort_by_key(|(x, _, ty)| match (&x.kind, ty) {
                (_, Some(Ref(Mode::Shared, _))) => 1,
                (_, Some(Ref(Mode::Mut, _))) => 2,
                (ExprKind::Lam { params, .. }, _) if params.iter().any(|(_, t)| t.is_none()) => 3,
                _ => 0,
            });
        }
        for (x, param, binding) in args {
            let ty = match binding {
                Some(t @ Meta(_)) => Some(self.zonk(&t)),
                other => other,
            };
            let expected = self.zonk(param);
            // An explicit exclusive argument may also be reborrowed at a shared call site.
            let shared_hint = self.shared_referent(&expected).is_some();
            let explicit = matches!(x.kind, ExprKind::Borrow(Mode::Mut, _))
                && (matches!(expected, Ref(Mode::Shared, _)) || shared_hint);
            let source = if explicit {
                Some(self.infer(x)?)
            } else {
                ty.clone()
            };
            if let Some(source) = source {
                let unknown = matches!(source, Meta(_))
                    && (matches!(expected, Ref(..))
                        || matches!(expected, Meta(i) if !self.constraints[i - self.first_id].view_free));
                if unknown || matches!(source, Ref(..)) {
                    let x = x.unannotated();
                    *self.type_slot(x.id) = Some(source.clone());
                    self.reborrow(
                        Reborrow {
                            id: x.id,
                            source,
                            param: expected,
                            span: x.span,
                        },
                        unknown || shared_hint,
                    )?;
                    continue;
                }
            }
            if let (ExprKind::Ann(..), Some(ty)) = (&x.kind, ty) {
                self.sub_at(&ty, param, x.span)?;
                continue;
            }
            self.check(x, param)?;
        }
        Ok(())
    }

    // A shared parameter determines the referent even while the source view's mode is open.
    fn shared_referent(&self, ty: &Ty) -> Option<Box<Ty>> {
        if !matches!(ty, Meta(_)) {
            return None;
        }
        self.reborrows
            .iter()
            .find_map(|arg| match self.zonk(&arg.param) {
                Ref(Mode::Shared, inner) if self.zonk(&arg.source) == *ty => Some(inner),
                _ => None,
            })
    }

    fn reborrow(&mut self, arg: Reborrow, defer: bool) -> Result<(), ErrorKind> {
        let source = self.zonk(&arg.source);
        let param = self.zonk(&arg.param);
        if defer
            && matches!(
                (&source, &param),
                (Meta(_), Meta(_) | Ref(Mode::Shared, _)) | (Ref(Mode::Mut, _), Meta(_))
            )
        {
            self.reborrows.push(arg);
            return Ok(());
        }
        let adjusted = match (source, &param) {
            (Ref(_, inner), Ref(Mode::Shared, _)) => Ref(Mode::Shared, inner),
            (ty, _) => ty,
        };
        self.sub_at(&adjusted, &param, arg.span)?;
        self.reborrow_types.push((arg.id, adjusted));
        Ok(())
    }

    fn propagate_reborrows(&mut self) -> Result<(), ErrorKind> {
        loop {
            let count = self.reborrows.len();
            for arg in std::mem::take(&mut self.reborrows) {
                self.reborrow(arg, true)?;
            }
            if self.reborrows.len() == count {
                return Ok(());
            }
        }
    }

    fn project_base(&mut self, base: ExprId, ty: Ty) -> Ty {
        if let Ref(_, inner) = ty {
            self.adjustments.insert(base, Adjustment::Deref);
            return *inner;
        }
        ty
    }

    fn type_text(&self, ty: &Ty) -> String {
        render(ty, 0, &mut HashMap::new(), &self.bindings.parameters)
    }

    fn sub_at(&mut self, src: &Ty, target: &Ty, span: TextRange) -> Result<(), ErrorKind> {
        self.sub(src, target)
            .inspect_err(|kind| self.blame_mismatch(*kind, span, src, |_| target.clone()))
    }

    fn blame_mismatch(
        &mut self,
        kind: ErrorKind,
        span: TextRange,
        src: &Ty,
        expected: impl FnOnce(&mut Self) -> Ty,
    ) {
        if kind == ErrorKind::Mismatch {
            let target = expected(self);
            self.type_mismatch(span, src, &target);
        } else {
            self.blame(kind, span);
        }
    }

    fn type_mismatch(&mut self, span: TextRange, src: &Ty, target: &Ty) -> ErrorKind {
        let (src, target) = (self.zonk(src), self.zonk(target));
        let found = self.type_text(&src);
        let (message, help) = if matches!(src, Ref(..))
            && matches!(target, Meta(i) if self.constraints[i - self.first_id].numeric == Numeric::Integer)
        {
            (
                format!("incompatible types: `{found}` is a view, expected an integer"),
                Some("dereference the view with `*`, for example `*r + 1`"),
            )
        } else {
            let help = matches!((&src, &target), (Ref(Mode::Mut, a), Ref(Mode::Shared, b)) if a == b)
                .then_some("`&mut` becomes `&` only as a call argument or method receiver; call the method on the `&mut` view directly, or reborrow it with `&*`");
            (
                format!(
                    "incompatible types: expected `{}`, found `{found}`",
                    self.type_text(&target)
                ),
                help,
            )
        };
        self.describe_error(ErrorKind::Mismatch, span, message, help)
    }

    fn describe_error(
        &mut self,
        kind: ErrorKind,
        span: TextRange,
        message: String,
        help: Option<&'static str>,
    ) -> ErrorKind {
        self.error = Some(Diagnostic {
            message,
            help,
            ..module::diagnostic(kind, span)
        });
        kind
    }

    fn operation(&mut self, operation: Operation, x: &Expr, source: Ty) -> Result<Ty, ErrorKind> {
        self.resolve_obligation(Obligation::Type {
            operation,
            source,
            result: None,
            span: x.span,
            subject: variable_name(x).map_or_else(|| "this value".into(), |n| format!("`{n}`")),
        })
    }

    fn needs_source(operation: Operation, ty: &Ty) -> bool {
        match (operation, ty) {
            (
                Operation::Index { .. } | Operation::Len { .. } | Operation::Loop { .. },
                Ref(_, inner),
            ) => matches!(inner.as_ref(), Meta(_)),
            _ => matches!(ty, Meta(_)),
        }
    }

    fn operation_type(
        &mut self,
        operation: Operation,
        source: Ty,
        subject: &str,
        span: TextRange,
    ) -> Result<Ty, ErrorKind> {
        match operation {
            Operation::Loop { id } => self.loop_item(id, &source, subject, span),
            Operation::Index { id, base } | Operation::Len { id, base } => {
                match self.project_base(base, source) {
                    Array { element, len } => {
                        self.array_lengths.insert(id, len);
                        Ok(*element)
                    }
                    ty => Err(self.unsupported(operation, span, subject, &ty)),
                }
            }
            Operation::Deref => match source {
                Ref(_, inner) => Ok(*inner),
                ty => Err(self.unsupported(operation, span, subject, &ty)),
            },
        }
    }

    fn resolve_obligation(&mut self, mut obligation: Obligation) -> Result<Ty, ErrorKind> {
        match &mut obligation {
            Obligation::Type {
                operation,
                source,
                result,
                span,
                subject,
            } => {
                let source = self.zonk(source);
                if Self::needs_source(*operation, &source) {
                    let ty = result.get_or_insert_with(|| self.meta()).clone();
                    self.pending.push(obligation);
                    return Ok(ty);
                }
                let ty = self.operation_type(*operation, source, subject, *span)?;
                if let Some(result) = result {
                    self.unify(result, &ty)
                        .inspect_err(|k| self.blame(*k, *span))?;
                }
                Ok(ty)
            }
            Obligation::Access {
                projections,
                mode,
                shared_error,
                root_error,
            } => {
                let mut root_error = *root_error;
                for projection in projections {
                    match self.zonk(&projection.base) {
                        Meta(_) => {
                            self.pending.push(obligation);
                            return Ok(Unit);
                        }
                        view @ Ref(Mode::Shared, _) if *mode == Mode::Mut => {
                            return Err(self.shared_view_error(
                                *shared_error,
                                projection.span,
                                &view,
                            ));
                        }
                        Ref(..) => root_error = None,
                        _ => {}
                    }
                }
                if let Some(root) = root_error {
                    let mut error = module::diagnostic(root.kind, root.span);
                    if root.captured {
                        error.help =
                            Some("closures capture by value; return the new value instead");
                    }
                    self.error = Some(error);
                    return Err(root.kind);
                }
                Ok(Unit)
            }
        }
    }

    fn shared_view_error(&mut self, kind: ErrorKind, span: TextRange, view: &Ty) -> ErrorKind {
        let view = self.type_text(view);
        let message = match kind {
            ErrorKind::NotMutable => {
                format!("cannot assign through a shared view of type `{view}`")
            }
            ErrorKind::SharedReborrow => {
                format!("cannot reborrow a shared view of type `{view}` as exclusive")
            }
            _ => unreachable!("invalid shared-view error"),
        };
        self.describe_error(
            kind,
            span,
            message,
            Some("pass an exclusive view `&mut` instead of `&`"),
        )
    }

    fn loop_item(
        &mut self,
        id: ExprId,
        source: &Ty,
        subject: &str,
        span: TextRange,
    ) -> Result<Ty, ErrorKind> {
        let (array, mode) = match source {
            Ref(mode, array) => (array.as_ref(), Some(*mode)),
            array => (array, None),
        };
        if let Array { element, len } = array {
            self.array_lengths.insert(id, *len);
            return Ok(match mode {
                Some(mode) => Ref(mode, element.clone()),
                None => element.as_ref().clone(),
            });
        }
        Err(self.unsupported(Operation::Loop { id }, span, subject, source))
    }

    fn unsupported(
        &mut self,
        operation: Operation,
        span: TextRange,
        subject: &str,
        ty: &Ty,
    ) -> ErrorKind {
        let unknown = Self::needs_source(operation, ty);
        let (verb, kind, help) = match operation {
            Operation::Loop { .. } => ("iterate over", ErrorKind::NotIterable, Some("`for` iterates over an array `[T; n]`, an array view `&[T; n]` or `&mut [T; n]`, or a range `lo..hi`; annotate the parameter, for example `(a : [u8; 2]) -> ...`")),
            Operation::Index { .. } if unknown => ("use", ErrorKind::Mismatch, Some("annotate the parameter, for example `(a : [u8; 2]) -> ...`")),
            Operation::Index { .. } => ("index", ErrorKind::Mismatch, None),
            Operation::Len { .. } => ("take the length of", ErrorKind::Mismatch, unknown.then_some("annotate the parameter, for example `(a : [u8; 2]) -> ...`")),
            Operation::Deref if unknown => ("dereference", ErrorKind::UnknownReceiver, Some("annotate the parameter with a view type, for example `(r : &u8) -> ...`")),
            Operation::Deref => ("dereference", ErrorKind::Mismatch, None),
        };
        let message = if unknown {
            let suffix = if matches!(operation, Operation::Index { .. }) {
                " as an array"
            } else {
                ""
            };
            format!("cannot {verb} {subject}{suffix}: its type is not known here")
        } else {
            format!("cannot {verb} a value of type `{}`", self.type_text(ty))
        };
        self.describe_error(kind, span, message, help)
    }

    fn for_loop(&mut self, e: &Expr, loop_: &hir::ForLoop) -> Result<Ty, ErrorKind> {
        let hir::ForLoop {
            pat,
            element,
            source,
            end,
            body,
        } = loop_;
        let ty = self.infer(source)?;
        let item = if let Some(end) = end {
            let integer = self.integer(source.span);
            self.unify(&ty, &integer)?;
            self.check(end, &integer)?;
            if let Meta(id) = integer {
                self.index_defaults.push(id);
            }
            integer
        } else {
            self.operation(Operation::Loop { id: e.id }, source, ty)?
        };
        *self.type_slot(*element) = Some(item.clone());
        let scope = self.env.len();
        self.pattern(pat, &item, source.span)?;
        if self.witness(&[item], vec![vec![pat.clone()]]).is_some() {
            return self.fail(ErrorKind::RefutableBinding, source.span);
        }
        let before = self.diverges;
        self.loops.push(false);
        let result = self.check(body, &Unit);
        self.loops.pop();
        self.env.truncate(scope);
        self.diverges = before;
        result?;
        Ok(Unit)
    }

    fn direct_builtin(&self, f: &Expr, name: &str) -> bool {
        matches!(&f.kind, ExprKind::Var(n) if n == name)
            && self.binding(name).is_none()
            && self
                .bindings
                .globals
                .get(name)
                .is_none_or(|(_, target)| target.is_none())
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
                if let Some(i) = self.binding(n) {
                    self.env[i].1.clone()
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
            ExprKind::Make(shape, args) => self.product(shape, args, None, e.span)?,
            ExprKind::Borrow(mode, x) => {
                let ty = self.infer_sigma(x)?;
                self.require_place(x, *mode, ErrorKind::SharedReborrow, Some(e.span))?;
                self.reference(*mode, ty)?
            }
            ExprKind::Deref(x) => {
                let t = self.infer(x)?;
                self.operation(Operation::Deref, x, t)?
            }
            ExprKind::Repeat { element, len } => {
                let ty = self.meta();
                self.constrain(
                    &ty,
                    Constraint {
                        usage: Grade::Copy,
                        ..Constraint::VIEW_FREE
                    },
                )?;
                self.check(element, &ty)?;
                Array {
                    element: ty.into(),
                    len: *len,
                }
            }
            ExprKind::Index { base, index } => {
                let source = self.infer(base)?;
                let elem = self.operation(
                    Operation::Index {
                        id: e.id,
                        base: base.unannotated().id,
                    },
                    base,
                    source,
                )?;
                let index_ty = self.infer(index)?;
                self.constrain(
                    &index_ty,
                    Constraint {
                        numeric: Numeric::Integer,
                        ..Constraint::ANY
                    },
                )
                .map_err(|kind| {
                    self.describe_error(
                        kind,
                        index.span,
                        format!(
                            "incompatible types: array index must be an integer, found `{}`",
                            self.type_text(&index_ty)
                        ),
                        None,
                    )
                })?;
                if let Meta(id) = index_ty {
                    self.index_defaults.push(id);
                }
                elem
            }
            ExprKind::Field(x, field) => {
                let ty = self.infer(x)?;
                let ty = self
                    .shared_referent(&ty)
                    .map_or(ty, |t| Ref(Mode::Shared, t));
                let ty = self.project_base(x.unannotated().id, ty);
                let (i, t) = self.field(&ty, field)?;
                self.fields.insert(e.id, i);
                t
            }
            ExprKind::Method(method, args, span) => {
                let receiver = self.infer(&args[0])?;
                let (base, view) = match (&receiver, self.shared_referent(&receiver)) {
                    (_, Some(inner)) => (*inner, Some(Mode::Shared)),
                    (Ref(mode, inner), _) => ((**inner).clone(), Some(*mode)),
                    _ => (receiver.clone(), None),
                };
                let name = match &base {
                    Named(n, _) => format!("{n}::{method}"),
                    Meta(_) => return self.fail(ErrorKind::UnknownReceiver, args[0].span),
                    _ => return self.fail(ErrorKind::UnknownMethod, *span),
                };
                let Some(&(target, Some(convention))) = self.bindings.methods.get(&name) else {
                    return self.fail(ErrorKind::UnknownMethod, *span);
                };
                self.targets.insert(e.id, target);
                let sig = self.open(self.bindings.globals[&name].0.clone(), None);
                let (params, result) = self.parts(sig, args.len())?;
                let x = args[0].unannotated();
                let ty = match convention {
                    Receiver::Value => {
                        if view.is_some() {
                            self.adjustments.insert(x.id, Adjustment::Deref);
                        }
                        base
                    }
                    Receiver::View(m) => {
                        let adjustment = if let Some(source) = view {
                            if m == Mode::Mut {
                                if matches!(receiver, Meta(_)) {
                                    self.unify(&receiver, &Ref(Mode::Mut, base.clone().into()))?;
                                } else if source == Mode::Shared {
                                    return Err(self.shared_view_error(
                                        ErrorKind::SharedReborrow,
                                        x.span,
                                        &Ref(source, base.into()),
                                    ));
                                }
                                self.check_access(
                                    x,
                                    Mode::Mut,
                                    ErrorKind::SharedReborrow,
                                    None,
                                    false,
                                )?;
                            }
                            Adjustment::Reborrow(m)
                        } else {
                            self.require_place(x, m, ErrorKind::SharedReborrow, None)?;
                            Adjustment::Borrow(m)
                        };
                        self.adjustments.insert(x.id, adjustment);
                        Ref(m, base.into())
                    }
                };
                self.sub(&ty, &params[0])?;
                self.arguments(&args[1..], &params[1..])?;
                if convention == Receiver::Value && view.is_some() {
                    self.constrain(
                        &self.zonk(&ty),
                        Constraint {
                            usage: Grade::Copy,
                            ..Constraint::ANY
                        },
                    )
                    .inspect_err(|kind| self.blame(*kind, x.span))?;
                }
                result
            }
            ExprKind::Match(x, arms) => self.match_expr(x, arms, e.span, None)?,
            ExprKind::App(f, xs) if self.direct_builtin(f, "len") => {
                let [x] = xs.as_slice() else {
                    return Err(ErrorKind::ArityMismatch);
                };
                let source = self.infer(x)?;
                self.operation(
                    Operation::Len {
                        id: e.id,
                        base: x.unannotated().id,
                    },
                    x,
                    source,
                )?;
                Integer(IntTy::Usize)
            }
            ExprKind::App(f, xs) => {
                let mut t = self.infer(f)?;
                // First-class `print` carries an unrestricted parameter bound, whereas a direct
                // unshadowed call borrows its argument in CFG lowering and may print linear values.
                let callee = f.unannotated();
                let builtin = self.direct_builtin(callee, "print");
                let annotated = callee.id != f.id;
                if builtin {
                    self.print_by_value.insert(e.id, annotated);
                }
                let print = builtin && !annotated;
                if print {
                    t = arrow(vec![self.meta()], Unit);
                    *self.type_slot(f.id) = Some(t.clone());
                }
                let (args, res) = self.parts(t, xs.len()).inspect_err(|error| {
                    if *error != ErrorKind::ArityMismatch {
                        self.error = Some(module::diagnostic(*error, f.span));
                    }
                })?;
                if print {
                    self.check(&xs[0], &args[0])?;
                } else {
                    self.arguments(xs, &args)?;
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
            ExprKind::For(loop_) => self.for_loop(e, loop_)?,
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
                        self.constrain(&ty, Constraint::COMPARABLE)?;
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
        if matches!(t, Meta(_)) && !self.reborrows.is_empty() {
            self.propagate_reborrows()?;
        }
        Ok(self.zonk(&t))
    }
}

fn variable_name(e: &Expr) -> Option<&str> {
    match &e.kind {
        ExprKind::Var(name) => Some(name),
        _ => None,
    }
}

fn tuple_text(args: &[Ty], names: &mut HashMap<usize, String>, bounds: &[Constraint]) -> String {
    let items = args
        .iter()
        .map(|t| render(t, 0, names, bounds))
        .collect::<Vec<_>>()
        .join(", ");
    if args.len() == 1 {
        format!("({items},)")
    } else {
        format!("({items})")
    }
}

fn render(t: &Ty, prec: u8, names: &mut HashMap<usize, String>, bounds: &[Constraint]) -> String {
    let (s, p) = match t {
        Ref(m, t) => (
            format!(
                "&{}{}",
                if *m == Mode::Mut { "mut " } else { "" },
                render(t, 2, names, bounds)
            ),
            3,
        ),
        Integer(name) => (name.name().into(), 3),
        Unit => ("()".into(), 3),
        Bool => ("bool".into(), 3),
        Meta(_) => ("_".into(), 3),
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
                .map(|t| render(t, 0, names, bounds))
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
        Array { element, len } => (format!("[{}; {len}]", render(element, 0, names, bounds)), 3),
        Tuple(items) => (tuple_text(items, names, bounds), 3),
        Arr(args, b) => {
            let domain = match args.as_slice() {
                [arg @ (Tuple(_) | Unit)] => format!("({})", render(arg, 2, names, bounds)),
                [arg] => render(arg, 2, names, bounds),
                args => tuple_text(args, names, bounds),
            };
            (format!("{domain} -> {}", render(b, 1, names, bounds)), 1)
        }
        All(ids, b) => {
            let body = render(b, 0, names, bounds);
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
                    render(&Rigid(*i), 0, names, bounds);
                    order.push(*i)
                }
            }
            (
                format!(
                    "forall {}. {}",
                    order
                        .iter()
                        .map(|i| if bounds[*i].numeric == Numeric::Comparable {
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
    fn bound_type(&self, name: &str) -> Option<usize> {
        self.vars
            .iter()
            .rev()
            .find(|(n, _)| n == name)
            .map(|(_, id)| *id)
    }

    fn resolve(&mut self, ty: &Type) -> Result<Ty, ErrorKind> {
        Ok(match ty {
            Type::Ref(m, t, span) => {
                let t = self.resolve(t)?;
                self.reference(*m, t)
                    .inspect_err(|k| self.blame(*k, *span))?
            }
            Type::Unit => Unit,
            Type::Apply(n, span, args) => self.nominal(n, *span, args)?,
            Type::Name(n, span)
                if self.bound_type(n).is_none() && self.bindings.data.contains_key(n) =>
            {
                self.nominal(n, *span, &[])?
            }
            Type::Name(n, span) => self
                .bound_type(n)
                .map(|id| {
                    self.bindings.parameters[id].param_site.get_or_insert(*span);
                    Rigid(id)
                })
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
            Type::Array { element, len } => {
                let t = self.resolve(element)?;
                self.constrain(&t, Constraint::VIEW_FREE)?;
                if t.contains_forall() {
                    return Err(ErrorKind::PolymorphicTypeArgument);
                }
                Array {
                    element: t.into(),
                    len: *len,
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
                let id = self.bindings.parameter(Constraint {
                    view_free: true,
                    ..Constraint::UNRESTRICTED
                });
                self.vars.push((n.clone(), id));
                id
            })
            .collect()
    }

    // An integer metavariable needs a concrete width and signedness by the end of checking.
    fn integer(&mut self, span: TextRange) -> Ty {
        let id = self.fresh();
        self.constraints[id - self.first_id] = Constraint {
            numeric: Numeric::Integer,
            ..Constraint::UNRESTRICTED
        };
        self.integers.push((id, span));
        Meta(id)
    }

    fn constrain(&mut self, t: &Ty, c: Constraint) -> Result<(), ErrorKind> {
        if let Meta(id) = t {
            debug_assert!(
                self.solutions[*id - self.first_id].is_none(),
                "constrain requires an unsolved meta"
            );
            self.constraints[*id - self.first_id].narrow(c);
            return Ok(());
        }
        if c.referent && matches!(t, Ref(..)) {
            return Err(ErrorKind::InvalidView);
        }
        if c.view_free || c.numeric != Numeric::None {
            let invalid = t.any(&mut |part| match part {
                Meta(i) => {
                    let bound = &mut self.constraints[*i - self.first_id];
                    bound.view_free = true;
                    false
                }
                Ref(..) => true,
                Rigid(i) | Skolem { binder: i, .. } => {
                    !self.bindings.parameters[*i].view_free
                        && self.bindings.parameters[*i].numeric == Numeric::None
                }
                _ => false,
            });
            if invalid {
                return Err(if c.numeric == Numeric::None {
                    ErrorKind::InvalidView
                } else {
                    ErrorKind::Mismatch
                });
            }
        }
        if c.usage < Grade::Linear || c.capture_site.is_some() {
            let actual = t.grade(&self.bindings, &mut |id| {
                self.constraints[id - self.first_id].narrow(Constraint {
                    referent: false,
                    ..c
                })
            });
            // Unrestricted type parameters (`Numeric::None` or a declared `Ord` binder with a site)
            // report `LinearTypeArgument`; unannotated operator metas (`true == tx`) fall through.
            if actual == Grade::Linear
                && c.usage == Grade::Affine
                && (c.numeric == Numeric::None || c.param_site.is_some())
            {
                self.linear_argument_site = c.param_site;
                return Err(ErrorKind::LinearTypeArgument);
            }
            if actual > c.usage {
                return Err(ErrorKind::Mismatch);
            }
            if let Some(span) = c
                .capture_site
                .filter(|_| actual != Grade::Copy || t.holds_view())
            {
                self.capture_error.get_or_insert(span);
            }
        }
        match (c.numeric, t) {
            (Numeric::None, _) | (_, Integer(_)) | (Numeric::Comparable, Bool | Unit) => Ok(()),
            (Numeric::Comparable, Rigid(i) | Skolem { binder: i, .. })
                if self.bindings.parameters[*i].numeric == Numeric::Comparable =>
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
        if let ExprKind::Ann(inner, _) = &e.kind {
            // CFG uses the instantiation at this use, including for polymorphic fields and arrays.
            *self.type_slot(inner.unannotated().id) = Some(ty.clone());
        }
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
                && matches!(self.zonk(t), Meta(i) if self.constraints[i - self.first_id].numeric == Numeric::None))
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
        let d = self
            .error
            .get_or_insert_with(|| module::diagnostic(kind, span));
        if kind == ErrorKind::LinearTypeArgument && d.related.is_none() {
            d.related = self
                .linear_argument_site
                .take()
                .map(|s| (s, "unrestricted type parameter used here"));
        }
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
        #[cfg(debug_assertions)]
        let depths = (
            self.env.len(),
            self.return_types.len(),
            self.loops.len(),
            self.diverges,
            self.returned,
        );
        self.return_types.push(res.clone());
        let loops = std::mem::take(&mut self.loops);
        let returned = std::mem::take(&mut self.returned);
        let diverges = std::mem::take(&mut self.diverges);
        let captured = captures.iter().filter_map(|n| self.binding(n)).collect();
        let captured_bindings = std::mem::replace(&mut self.captured_bindings, captured);
        let result = (|| {
            let cx = &mut *self;
            let mut args = args.unwrap_or_default().into_iter();
            for (i, (n, ann)) in params.iter().enumerate() {
                let ty = match (
                    args.next(),
                    ann.as_ref().map(|a| cx.resolve(a)).transpose()?,
                ) {
                    (Some(arg), Some(ann)) => {
                        cx.sub_at(&arg, &ann, e.span)?;
                        ann
                    }
                    (arg, ann) => ann.or(arg).unwrap_or_else(|| cx.meta()),
                };
                if ann.is_none() && matches!(cx.zonk(&ty), Meta(_)) {
                    cx.unannotated_params.push(cx.env.len());
                }
                cx.bind(&hir::Bound(ExprId(params.0 .0 + i), n.clone()), ty, false);
            }
            let cap = Constraint {
                capture_site: Some(e.span),
                ..Constraint::ANY
            };
            for i in cx.captured_bindings.clone() {
                cx.constrain(&cx.zonk(&cx.env[i].1), cap)?;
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
        self.unannotated_params
            .truncate(self.unannotated_params.partition_point(|&i| i < start));
        let param_tys = self.env.drain(start..).map(|(_, t, _)| t).collect();
        self.captured_bindings = captured_bindings;
        self.diverges = diverges;
        self.returned = returned;
        self.return_types.pop();
        debug_assert!(self.loops.is_empty(), "lambda body leaked a loop");
        self.loops = loops;
        #[cfg(debug_assertions)]
        debug_assert_eq!(
            depths,
            (
                self.env.len(),
                self.return_types.len(),
                self.loops.len(),
                self.diverges,
                self.returned
            ),
            "lambda body leaked inference state"
        );
        result.map(|r| arrow(param_tys, r))
    }

    fn block(
        &mut self,
        stmts: &[Stmt],
        tail: Option<&Expr>,
        expected: Option<(&Ty, TextRange)>,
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
        expected: Option<(&Ty, TextRange)>,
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
                Stmt::Store(place, value) => {
                    let ty = self.infer_sigma(place)?;
                    self.require_place(place, Mode::Mut, ErrorKind::NotMutable, None)?;
                    self.check(value, &ty)?;
                }
                Stmt::Expr(e) => {
                    self.infer(e)?;
                }
            }
        }
        match (tail, expected) {
            (Some(e), Some((t, _))) => {
                self.check(e, t)?;
                Ok(t.clone())
            }
            (Some(e), None) => self.infer_sigma(e),
            (None, _) if self.diverges => Ok(self.meta()),
            (None, Some((t, span))) => {
                self.sub_at(&Unit, t, span)?;
                Ok(Unit)
            }
            (None, None) => Ok(Unit),
        }
    }
}
