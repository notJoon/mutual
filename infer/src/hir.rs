//! Input to the type checker after lowering. Source ranges are byte offsets.
use crate::IntTy;
use text_size::TextRange;

/// Identifies a binding, expression, or store target across all fragments of one [`crate::Session`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct ExprId(
    /// The index assigned by the caller.
    pub usize,
);

/// A declared type or constructor name with the scope that declares it. The prelude is an outer
/// scope, so a module can declare the same name, and its declaration shadows the prelude's.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Name {
    /// The name as source spells it.
    pub text: String,
    /// Whether the prelude declares it.
    pub prelude: bool,
}

impl Name {
    /// Names a module declaration.
    pub fn module(text: impl Into<String>) -> Self {
        Self {
            text: text.into(),
            prelude: false,
        }
    }

    /// Names a prelude declaration.
    pub fn prelude(text: impl Into<String>) -> Self {
        Self {
            text: text.into(),
            prelude: true,
        }
    }

    /// Names the built-in `Box`, which no declaration can shadow.
    pub fn boxed() -> Self {
        Self::module("Box")
    }
}

/// Writes the name as source spells it.
impl std::fmt::Display for Name {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.text)
    }
}

/// Identifies a unary operator.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnOp {
    /// Applies `!`.
    Not,
    /// Applies `-`.
    Neg,
}

/// Identifies a binary operator.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BinOp {
    /// Operates on integers.
    Arith(ArithOp),
    /// Compares two values.
    Cmp(CmpOp),
    /// Combines Boolean values.
    Logic(LogicOp),
}

/// An integer arithmetic or bitwise operator.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ArithOp {
    /// Applies `+`.
    Add,
    /// Applies `-`.
    Sub,
    /// Applies `*`.
    Mul,
    /// Applies `+%`.
    WrappingAdd,
    /// Applies `-%`.
    WrappingSub,
    /// Applies `*%`.
    WrappingMul,
    /// Applies `+|`.
    SaturatingAdd,
    /// Applies `-|`.
    SaturatingSub,
    /// Applies `/`.
    Div,
    /// Applies `%`.
    Rem,
    /// Applies `<<`.
    Shl,
    /// Applies `>>`.
    Shr,
    /// Applies `&`.
    BitAnd,
    /// Applies `|`.
    BitOr,
    /// Applies `^`.
    BitXor,
}

/// A comparison operator.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CmpOp {
    /// Applies `==`.
    Eq,
    /// Applies `!=`.
    Ne,
    /// Applies `<`.
    Lt,
    /// Applies `<=`.
    Le,
    /// Applies `>`.
    Gt,
    /// Applies `>=`.
    Ge,
}

/// A Boolean operator whose left operand can determine the result on its own.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LogicOp {
    /// Applies `&&`.
    And,
    /// Applies `||`.
    Or,
}

impl CmpOp {
    /// Applies the comparison to an ordering.
    pub fn compare(self, order: std::cmp::Ordering) -> bool {
        match self {
            Self::Eq => order.is_eq(),
            Self::Ne => order.is_ne(),
            Self::Lt => order.is_lt(),
            Self::Le => order.is_le(),
            Self::Gt => order.is_gt(),
            Self::Ge => order.is_ge(),
        }
    }
}

#[derive(Debug, Clone)]
/// A type annotation in the source program.
pub enum Type {
    /// A shared or exclusive view.
    Ref(Mode, Box<Type>, TextRange),
    /// The empty tuple type.
    Unit,
    /// A type name and its source location.
    Name(String, TextRange),
    /// A type left to inference, which no source type can spell. Holes with the same id stand
    /// for one type within a function body. Only lowering produces it.
    #[doc(hidden)]
    Hole(ExprId),
    /// A nominal type name, its source range, and arguments that must contain no `for<..>`.
    Apply(String, TextRange, Vec<Type>),
    /// A declared type that lowering already resolved, as an `impl` head is before the impl's
    /// type parameters enter scope, with its source range and arguments. Only lowering
    /// produces it.
    #[doc(hidden)]
    Declared(Box<Name>, TextRange, Vec<Type>),
    /// The type of field `.1` of record `.0` under the type arguments `.2`, as the record
    /// declares it, whatever the names in it mean where the field type is used. Only lowering
    /// produces it.
    #[doc(hidden)]
    Field(Box<Name>, usize, Vec<Type>),
    /// An ordered tuple of component types.
    Tuple(Vec<Type>),
    /// A fixed-length array.
    Array {
        /// Type of each element.
        element: Box<Type>,
        /// Number of elements.
        len: usize,
    },
    /// The parameters of a single call and its result. A tuple parameter counts as one argument.
    Arrow(Vec<Type>, Box<Type>),
    /// Type variables bound over a body.
    Forall(Vec<String>, Box<Type>),
}

impl Type {
    /// Reports whether `name` spells a primitive type.
    pub fn is_primitive(name: &str) -> bool {
        name == "bool" || crate::IntTy::from_suffix(name).is_some()
    }

    /// Reports whether the type refers to the type variable `name`. An inner `for<..>` that binds
    /// the same name hides it.
    pub fn mentions(&self, name: &str) -> bool {
        self.any(&mut |t| match t {
            Type::Name(n, _) => Some(n == name),
            Type::Apply(n, ..) if n == name => Some(true),
            Type::Forall(names, _) if names.iter().any(|n| n == name) => Some(false),
            _ => None,
        })
    }

    /// Rebuilds the type bottom up. Where `f` returns a type, that type replaces the whole
    /// subtree, and elsewhere the children are rebuilt.
    pub fn map(&self, f: &mut impl FnMut(&Type) -> Option<Type>) -> Type {
        if let Some(t) = f(self) {
            return t;
        }
        let all = |ts: &[Type], f: &mut _| ts.iter().map(|t| t.map(f)).collect();
        match self {
            Type::Ref(m, t, span) => Type::Ref(*m, t.map(f).into(), *span),
            Type::Apply(n, span, ts) => Type::Apply(n.clone(), *span, all(ts, f)),
            Type::Declared(n, span, ts) => Type::Declared(n.clone(), *span, all(ts, f)),
            Type::Field(n, i, ts) => Type::Field(n.clone(), *i, all(ts, f)),
            Type::Tuple(ts) => Type::Tuple(all(ts, f)),
            Type::Array { element, len } => Type::Array {
                element: element.map(f).into(),
                len: *len,
            },
            Type::Arrow(ps, r) => Type::Arrow(all(ps, f), r.map(f).into()),
            Type::Forall(names, body) => Type::Forall(names.clone(), body.map(f).into()),
            Type::Unit | Type::Name(..) | Type::Hole(_) => self.clone(),
        }
    }

    /// Reports whether some subtree satisfies `p`. Where `p` returns an answer, that answer
    /// stands for the whole subtree, and elsewhere the children are searched.
    pub fn any(&self, p: &mut impl FnMut(&Type) -> Option<bool>) -> bool {
        if let Some(answer) = p(self) {
            return answer;
        }
        match self {
            Type::Apply(_, _, ts)
            | Type::Declared(_, _, ts)
            | Type::Field(_, _, ts)
            | Type::Tuple(ts) => ts.iter().any(|t| t.any(p)),
            Type::Arrow(ps, r) => ps.iter().any(|t| t.any(p)) || r.any(p),
            Type::Ref(_, t, _) | Type::Array { element: t, .. } | Type::Forall(_, t) => t.any(p),
            Type::Unit | Type::Name(..) | Type::Hole(_) => false,
        }
    }
}

/// Polymorphic functions available in the prelude.
#[derive(Debug, Clone, Copy)]
pub enum Builtin {
    /// Writes the operand and a newline.
    Print,
    /// Wraps its operand.
    Box,
    /// Extracts a boxed value.
    Unbox,
    /// Stops execution with a runtime error.
    Panic,
}

impl Builtin {
    /// Recognizes a prelude function by its source name.
    pub fn named(name: &str) -> Option<Self> {
        match name {
            "print" => Some(Self::Print),
            "box" => Some(Self::Box),
            "unbox" => Some(Self::Unbox),
            "panic" => Some(Self::Panic),
            _ => None,
        }
    }
}

/// A product or variant layout, in declaration order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Shape {
    /// Tuple elements use numeric projections.
    Tuple,
    /// A fixed-length array in index order.
    Array,
    /// A named record with ordered field labels.
    Record(Name, Vec<String>),
    /// A tagged enum payload.
    Variant(Name),
    /// A box containing one value.
    Box,
}

impl Shape {
    /// Writes `values` in declaration order to `f` using source notation and propagates formatting errors.
    /// For each nested value, `product` supplies its shape and fields or `None` to use its own formatter.
    ///
    /// # Panics
    ///
    /// Panics for an empty box or a record with fewer labels than values.
    pub fn display<'a, T: std::fmt::Display>(
        &'a self,
        values: &'a [T],
        f: &mut std::fmt::Formatter<'_>,
        product: impl Fn(&'a T) -> Option<(&'a Shape, &'a [T])>,
    ) -> std::fmt::Result {
        self.display_with(values, f, product, std::fmt::Display::fmt)
    }

    /// Formats nested products iteratively, delegating leaf values to the caller.
    pub fn display_with<'a, T>(
        &'a self,
        values: &'a [T],
        f: &mut std::fmt::Formatter<'_>,
        product: impl Fn(&'a T) -> Option<(&'a Shape, &'a [T])>,
        leaf: impl Fn(&'a T, &mut std::fmt::Formatter<'_>) -> std::fmt::Result,
    ) -> std::fmt::Result {
        enum Part<'a, T> {
            Text(&'a str),
            Value(&'a T),
            Product(&'a Shape, &'a [T]),
        }
        let mut pending = vec![Part::Product(self, values)];
        while let Some(part) = pending.pop() {
            match part {
                Part::Text(s) => f.write_str(s)?,
                Part::Value(v) => match product(v) {
                    Some((shape, fields)) => pending.push(Part::Product(shape, fields)),
                    None => leaf(v, f)?,
                },
                Part::Product(shape, values) => {
                    match shape {
                        Shape::Box => {
                            pending.push(Part::Value(&values[0]));
                            continue;
                        }
                        Shape::Variant(n) if values.is_empty() => {
                            f.write_str(&n.text)?;
                            continue;
                        }
                        Shape::Record(n, _) | Shape::Variant(n) => f.write_str(&n.text)?,
                        Shape::Tuple | Shape::Array => {}
                    }
                    if matches!(shape, Shape::Record(..)) {
                        if values.is_empty() {
                            f.write_str(" {}")?;
                            continue;
                        }
                        f.write_str(" { ")?;
                        pending.push(Part::Text(" }"));
                    } else if *shape == Shape::Array {
                        f.write_str("[")?;
                        pending.push(Part::Text("]"));
                    } else {
                        f.write_str("(")?;
                        pending.push(Part::Text(")"));
                    }
                    if *shape == Shape::Tuple && values.len() == 1 {
                        pending.push(Part::Text(","));
                    }
                    for (i, v) in values.iter().enumerate().rev() {
                        pending.push(Part::Value(v));
                        if let Shape::Record(_, labels) = shape {
                            pending.push(Part::Text(": "));
                            pending.push(Part::Text(&labels[i]));
                        }
                        if i != 0 {
                            pending.push(Part::Text(", "));
                        }
                    }
                }
            }
        }
        Ok(())
    }
}

/// One declared nominal type.
#[derive(Debug, Clone)]
pub struct Data {
    /// Declared type name.
    pub name: Name,
    /// Source location of the name.
    pub span: TextRange,
    /// Declared minimum grade (`copy` -> `Copy`, default -> `Affine`, `linear` -> `Linear`).
    /// Generic `Affine` declarations with unconditionally linear fields promote to `Linear`.
    pub grade: crate::Grade,
    /// Formal type parameters.
    pub params: Vec<String>,
    /// Comparable type parameters.
    pub ord: Vec<String>,
    /// Record or variant constructors with their payload types in declaration order.
    pub constructors: Vec<(Shape, Vec<Type>)>,
}

/// Pairs a binding or parameter list with its first [`ExprId`].
#[derive(Debug, Clone)]
pub struct Bound<T>(pub ExprId, pub T);

/// Parameter names and annotations paired with parameter zero's [`ExprId`].
pub type Params<T> = Bound<Vec<(String, T)>>;

impl<T> std::ops::Deref for Bound<T> {
    type Target = T;
    fn deref(&self) -> &T {
        &self.1
    }
}

/// The source and binding of a for loop, with an optional range endpoint.
#[derive(Debug, Clone)]
pub struct ForLoop {
    /// Irrefutable per-iteration binding.
    pub pat: Pattern,
    /// Type slot for the yielded value.
    pub element: ExprId,
    /// Array, view, or lower bound.
    pub source: Box<Expr>,
    /// Exclusive upper bound for range iteration.
    pub end: Option<Box<Expr>>,
    /// Loop body.
    pub body: Box<Expr>,
}

/// A pattern whose expected type comes from the value being matched.
#[derive(Debug, Clone)]
pub enum Pattern {
    /// Matches any value, binding a name when `Some` or acting as an unlocated synthetic wildcard
    /// when `None` (used internally during exhaustiveness checking).
    Any(Option<Bound<String>>),
    /// A source `_` wildcard, recording an [`ExprId`] for its matched [`crate::Grade`] and its
    /// span so ownership checking can reject discarding a linear value.
    Discard(ExprId, TextRange),
    /// Matches a tuple, record, or enum variant in declaration order, located by its span.
    Product(Shape, Vec<Pattern>, TextRange),
    /// Matches a Boolean.
    Bool(bool, TextRange),
    /// Matches a machine integer.
    Integer(i128, Option<IntTy>, TextRange),
    /// Matches unit.
    Unit(TextRange),
}

impl Pattern {
    /// Appends bound names to `out` in product layout order.
    pub fn bindings<'a>(&'a self, out: &mut Vec<&'a str>) {
        match self {
            Self::Any(Some(n)) => out.push(n),
            Self::Product(_, ps, _) => {
                for p in ps {
                    p.bindings(out);
                }
            }
            _ => {}
        }
    }
}

/// Writes the pattern in source notation.
impl std::fmt::Display for Pattern {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Any(Some(n)) => f.write_str(n),
            Self::Any(None) | Self::Discard(..) => f.write_str("_"),
            Self::Unit(_) => f.write_str("()"),
            Self::Bool(b, _) => write!(f, "{b}"),
            Self::Integer(n, suffix, _) => write!(f, "{n}{}", suffix.map_or("", IntTy::name)),
            Self::Product(shape, ps, _) => shape.display(ps, f, |p| match p {
                Self::Product(shape, ps, _) => Some((shape, ps.as_slice())),
                _ => None,
            }),
        }
    }
}

/// A match arm with a pattern (`.0`), an optional Boolean guard (`.1`), and a result (`.2`).
/// Only an arm without a guard counts towards exhaustiveness.
#[derive(Debug, Clone)]
pub struct Arm(pub Pattern, pub Option<Expr>, pub Expr);

#[derive(Debug, Clone)]
/// A source module ready for checking.
pub struct Module {
    /// Declared nominal types.
    pub data: Vec<Data>,
    /// Module functions in source order.
    pub functions: Vec<Function>,
}

#[derive(Debug, Clone)]
/// A function declaration with its signature and body.
pub struct Function {
    /// The source range of the function name.
    pub name_span: TextRange,
    /// The declared function name, written `T::f` for a method.
    pub name: String,
    /// The type that declares the function as a method.
    pub owner: Option<Name>,
    /// Declared `pub`, so callers judge it by its signature.
    pub public: bool,
    /// Type parameters in declaration order.
    pub type_params: Vec<String>,
    /// Parameters constrained to comparable values.
    pub ord: Vec<String>,
    /// Calling convention of the receiver, if present.
    pub receiver: Option<Receiver>,
    /// Parameter names and declared types.
    pub params: Params<Type>,
    /// The declared return type, absent for the inferred REPL entry.
    pub result: Option<Type>,
    /// The function body.
    pub body: Expr,
}

#[derive(Debug, Clone)]
/// An expression with its source range and identity.
pub struct Expr {
    /// An identifier unique across the checking session.
    pub id: ExprId,
    /// The source range in bytes.
    pub span: TextRange,
    /// The contents of this expression.
    pub kind: ExprKind,
}

impl Expr {
    /// The expression inside any enclosing type annotations.
    pub fn unannotated(&self) -> &Expr {
        let mut e = self;
        while let ExprKind::Ann(inner, _) = &e.kind {
            e = inner;
        }
        e
    }
}

// Both passes visit the same children, through mutable or shared references respectively.
macro_rules! visit_children {
    ($e:ident, $visit:ident $(, $borrow:ident)?) => {{
        use ExprKind as E;
        match &$($borrow)? $e.kind {
            E::Borrow(_, x) | E::Deref(x) | E::Field(x, _) | E::Repeat { element: x, .. }
            | E::Loop(x) | E::Unary(_, x) | E::Lam { body: x, .. } | E::Ann(x, _) => $visit(x),
            E::Binary(_, x, y) | E::Index { base: x, index: y } => {
                $visit(x);
                $visit(y);
            }
            E::Make(_, fields) => {
                for (_, x) in fields {
                    $visit(x);
                }
            }
            E::App(f, args) => {
                $visit(f);
                for x in args {
                    $visit(x);
                }
            }
            E::Method(_, args, _) => {
                for x in args {
                    $visit(x);
                }
            }
            E::Match(x, arms) => {
                $visit(x);
                for Arm(_, guard, body) in arms {
                    if let Some(g) = guard {
                        $visit(g);
                    }
                    $visit(body);
                }
            }
            E::Block(stmts, tail) => {
                for stmt in stmts {
                    match stmt {
                        Stmt::Bind(_, _, x) | Stmt::Destructure(_, _, _, x) | Stmt::Expr(x) => $visit(x),
                        Stmt::Store(place, _, value) => {
                            $visit(place);
                            $visit(value);
                        }
                        Stmt::Declare(..) => {}
                    }
                }
                if let Some(x) = tail {
                    $visit(x);
                }
            }
            E::If(c, y, n) => {
                $visit(c);
                $visit(y);
                if let Some(x) = n {
                    $visit(x);
                }
            }
            E::For(loop_) => {
                let ForLoop { source, end, body, .. } = &$($borrow)? **loop_;
                $visit(source);
                if let Some(x) = end {
                    $visit(x);
                }
                $visit(body);
            }
            E::Return(Some(x)) => $visit(x),
            E::Var(_) | E::Integer { .. } | E::Bool(_) | E::Unit | E::Break | E::Continue | E::Return(None) => {}
        }
    }};
}

pub(super) fn visit_children(e: &Expr, mut visit: impl FnMut(&Expr)) {
    visit_children!(e, visit);
}

/// Erases checked annotations, retaining the inner expression's id and source range.
pub fn strip_annotations(e: &mut Expr) {
    while matches!(e.kind, ExprKind::Ann(..)) {
        let ExprKind::Ann(inner, _) = std::mem::replace(&mut e.kind, ExprKind::Unit) else {
            unreachable!()
        };
        *e = *inner;
    }
    visit_children!(e, strip_annotations, mut);
}

/// Whether this body still contains a type annotation.
pub fn has_annotations(e: &Expr) -> bool {
    if matches!(e.kind, ExprKind::Ann(..)) {
        return true;
    }
    let mut found = false;
    let mut visit = |child: &Expr| found |= has_annotations(child);
    visit_children!(e, visit);
    found
}

#[derive(Debug, Clone)]
/// The operation performed by an expression.
pub enum ExprKind {
    /// Borrows a place.
    Borrow(Mode, Box<Expr>),
    /// Selects the place addressed by a view.
    Deref(Box<Expr>),
    /// A decimal integer literal.
    Integer {
        /// Signed value, or None when it exceeds i128.
        value: Option<i128>,
        /// Explicit machine type, if present.
        suffix: Option<IntTy>,
    },
    /// A Boolean literal.
    Bool(bool),
    /// The unit value.
    Unit,
    /// A variable reference.
    Var(String),
    /// Constructs a product from initializers in source order, each paired with its declaration index.
    Make(Shape, Vec<(usize, Expr)>),
    /// Projects a named or numeric field.
    Field(Box<Expr>, String),
    /// An indexed place.
    Index {
        /// Array or array view being indexed.
        base: Box<Expr>,
        /// Integer position of the element.
        index: Box<Expr>,
    },
    /// Evaluates the element once and copies it into each slot.
    Repeat {
        /// Expression evaluated once to supply the repeated element.
        element: Box<Expr>,
        /// Number of elements.
        len: usize,
    },
    /// Calls the named method with the receiver as its first argument. The range spans the method name.
    Method(String, Vec<Expr>, TextRange),
    /// Selects the first matching guarded arm.
    Match(Box<Expr>, Vec<Arm>),
    /// A function applied to arguments.
    App(Box<Expr>, Vec<Expr>),
    /// A lambda with optionally annotated parameters.
    Lam {
        /// Parameter names and optional annotations.
        params: Params<Option<Type>>,
        /// Free local names, in order of first use.
        captures: Vec<String>,
        /// The expression evaluated on a call.
        body: Box<Expr>,
    },
    /// An expression with an explicit type.
    Ann(Box<Expr>, Type),
    /// Statements followed by an optional tail expression.
    Block(Vec<Stmt>, Option<Box<Expr>>),
    /// A conditional with an optional alternative.
    If(Box<Expr>, Box<Expr>, Option<Box<Expr>>),
    /// An unconditional loop.
    Loop(Box<Expr>),
    /// Iterates an array, array view, or half-open integer range.
    For(Box<ForLoop>),
    /// Exits the enclosing loop.
    Break,
    /// Starts the next loop iteration.
    Continue,
    /// Returns an optional value from the enclosing function.
    Return(Option<Box<Expr>>),
    /// Applies a unary operator.
    Unary(UnOp, Box<Expr>),
    /// Applies a binary operator.
    Binary(BinOp, Box<Expr>, Box<Expr>),
}

/// How a statement binds its names.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Binding {
    /// Source names that keep their value.
    Immutable,
    /// A source name that can be reassigned.
    Mutable,
    /// Names that lowering introduces and source cannot spell. They keep their value, and
    /// diagnostics describe them as temporaries.
    Hidden,
}

#[derive(Debug, Clone)]
/// A statement in a block.
pub enum Stmt {
    /// Binds a name to an initializer. A mutable local shares one instantiation across its uses.
    /// Any other local preserves the initializer's declared quantifiers.
    Bind(Bound<String>, Binding, Expr),
    /// Destructures an irrefutable pattern into immutable or hidden names.
    Destructure(Pattern, TextRange, Binding, Expr),
    /// Declares a mutable local whose assignments must satisfy the full type, including any `for<..>`.
    Declare(Bound<String>, Type),
    /// Writes to a local or projected place. A compound assignment `p op= e` carries its operator
    /// and the statement's range, evaluates the place once, and stores `p op e`.
    Store(Expr, Option<(ArithOp, TextRange)>, Expr),
    /// Evaluates an expression for its effects.
    Expr(Expr),
}

/// Access granted by a view.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// Read-only access.
    Shared,
    /// Exclusive read/write access.
    Mut,
}

/// Method receiver convention.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Receiver {
    /// Takes ownership of the receiver.
    Value,
    /// Borrows the receiver with the given access mode.
    View(Mode),
}

/// Returns names from `outer` that the lambda captures, once each in order of first use.
/// Parameters and locals shadow outer names. Nested lambdas contribute their declared captures.
pub fn free_vars(outer: &[String], params: &[(String, Option<Type>)], body: &Expr) -> Vec<String> {
    fn visit<'a>(e: &'a Expr, bound: &mut Vec<&'a str>, names: &mut Vec<String>, outer: &[String]) {
        use ExprKind as E;
        let record = |n: &String, bound: &[&str], names: &mut Vec<String>| {
            if !bound.contains(&n.as_str()) && outer.contains(n) && !names.contains(n) {
                names.push(n.clone());
            }
        };
        match &e.kind {
            E::Var(n) => record(n, bound, names),
            E::Lam { captures, .. } => {
                for n in captures {
                    record(n, bound, names);
                }
            }
            E::Block(stmts, tail) => {
                let start = bound.len();
                for stmt in stmts {
                    match stmt {
                        Stmt::Bind(n, _, value) => {
                            visit(value, bound, names, outer);
                            bound.push(n);
                        }
                        Stmt::Destructure(p, _, _, v) => {
                            visit(v, bound, names, outer);
                            p.bindings(bound);
                        }
                        Stmt::Declare(n, _) => bound.push(n),
                        Stmt::Store(place, _, value) => {
                            visit(place, bound, names, outer);
                            visit(value, bound, names, outer);
                        }
                        Stmt::Expr(value) => visit(value, bound, names, outer),
                    }
                }
                if let Some(tail) = tail {
                    visit(tail, bound, names, outer);
                }
                bound.truncate(start);
            }
            E::If(c, a, b) => {
                visit(c, bound, names, outer);
                visit(a, bound, names, outer);
                if let Some(b) = b {
                    visit(b, bound, names, outer);
                }
            }
            E::Make(_, args) => {
                for (_, a) in args {
                    visit(a, bound, names, outer);
                }
            }
            E::Method(_, args, _) => {
                for a in args {
                    visit(a, bound, names, outer);
                }
            }
            E::Borrow(_, x) | E::Deref(x) | E::Field(x, _) => visit(x, bound, names, outer),
            E::For(loop_) => {
                let ForLoop {
                    pat,
                    source,
                    end,
                    body,
                    ..
                } = &**loop_;
                visit(source, bound, names, outer);
                if let Some(end) = end {
                    visit(end, bound, names, outer);
                }
                let start = bound.len();
                pat.bindings(bound);
                visit(body, bound, names, outer);
                bound.truncate(start);
            }
            E::Match(x, arms) => {
                visit(x, bound, names, outer);
                for Arm(p, g, b) in arms {
                    let start = bound.len();
                    p.bindings(bound);
                    if let Some(g) = g {
                        visit(g, bound, names, outer);
                    }
                    visit(b, bound, names, outer);
                    bound.truncate(start);
                }
            }
            E::App(f, args) => {
                visit(f, bound, names, outer);
                for arg in args {
                    visit(arg, bound, names, outer);
                }
            }
            E::Binary(_, a, b) | E::Index { base: a, index: b } => {
                visit(a, bound, names, outer);
                visit(b, bound, names, outer);
            }
            E::Repeat { element: x, .. }
            | E::Loop(x)
            | E::Return(Some(x))
            | E::Ann(x, _)
            | E::Unary(_, x) => visit(x, bound, names, outer),
            E::Unit | E::Integer { .. } | E::Bool(_) | E::Return(None) | E::Break | E::Continue => {
            }
        }
    }

    let mut bound = params.iter().map(|(n, _)| n.as_str()).collect();
    let mut names = Vec::new();
    visit(body, &mut bound, &mut names, outer);
    names
}
