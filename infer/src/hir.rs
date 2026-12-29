//! Input to the type checker after lowering. Source ranges are byte offsets.
use crate::IntTy;
use text_size::TextRange;

/// Identifies a binding, expression, or store target across all fragments of one [`crate::Session`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct ExprId(
    /// The index assigned by the caller.
    pub usize,
);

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
    /// The empty tuple type.
    Unit,
    /// A type name and its source location.
    Name(String, TextRange),
    /// A nominal type name, its source range, and arguments that must contain no `forall`.
    Apply(String, TextRange, Vec<Type>),
    /// An ordered tuple of component types.
    Tuple(Vec<Type>),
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
}

impl Builtin {
    /// Recognizes `print`, `box`, and `unbox` by their source names.
    pub fn named(name: &str) -> Option<Self> {
        match name {
            "print" => Some(Self::Print),
            "box" => Some(Self::Box),
            "unbox" => Some(Self::Unbox),
            _ => None,
        }
    }
}

/// A product or variant layout, in declaration order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Shape {
    /// Tuple elements use numeric projections.
    Tuple,
    /// A named record with ordered field labels.
    Record(String, Vec<String>),
    /// A tagged enum payload.
    Variant(String),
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
                    None => v.fmt(f)?,
                },
                Part::Product(shape, values) => {
                    match shape {
                        Shape::Box => {
                            pending.push(Part::Value(&values[0]));
                            continue;
                        }
                        Shape::Variant(n) if values.is_empty() => {
                            f.write_str(n)?;
                            continue;
                        }
                        Shape::Record(n, _) | Shape::Variant(n) => f.write_str(n)?,
                        Shape::Tuple => {}
                    }
                    if matches!(shape, Shape::Record(..)) {
                        if values.is_empty() {
                            f.write_str(" {}")?;
                            continue;
                        }
                        f.write_str(" { ")?;
                        pending.push(Part::Text(" }"));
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
    pub name: String,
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

/// A pattern whose expected type comes from the value being matched.
#[derive(Debug, Clone)]
pub enum Pattern {
    /// Matches any value, binding a name when `Some` or acting as an unlocated synthetic wildcard
    /// when `None` (used internally during exhaustiveness checking).
    Any(Option<Bound<String>>),
    /// A source `_` wildcard, recording an [`ExprId`] for its matched [`crate::Grade`] and its
    /// span so ownership checking can reject discarding a linear value.
    Discard(ExprId, TextRange),
    /// Matches a tuple, record, or enum variant in declaration order.
    Product(Shape, Vec<Pattern>),
    /// Matches a Boolean.
    Bool(bool),
    /// Matches a machine integer.
    Integer(i128, Option<IntTy>),
    /// Matches unit.
    Unit,
}

impl Pattern {
    /// Appends bound names to `out` in product layout order.
    pub fn bindings<'a>(&'a self, out: &mut Vec<&'a str>) {
        match self {
            Self::Any(Some(n)) => out.push(n),
            Self::Product(_, ps) => {
                for p in ps {
                    p.bindings(out);
                }
            }
            _ => {}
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
    /// The declared function name.
    pub name: String,
    /// Type parameters in declaration order.
    pub type_params: Vec<String>,
    /// Parameters constrained to comparable values.
    pub ord: Vec<String>,
    /// Whether this method takes a value receiver.
    pub receiver: bool,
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

#[derive(Debug, Clone)]
/// The operation performed by an expression.
pub enum ExprKind {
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

#[derive(Debug, Clone)]
/// A statement in a block.
pub enum Stmt {
    /// Binds a name to an initializer. A true flag shares one instantiation across uses of the
    /// mutable local. An immutable local preserves the initializer's declared quantifiers.
    Bind(Bound<String>, bool, Expr),
    /// Destructures an irrefutable pattern.
    Destructure(Pattern, TextRange, Expr),
    /// Declares a mutable local whose assignments must satisfy the full type, including any `forall`.
    Declare(Bound<String>, Type),
    /// Writes a value to a place. When `Place::Var::fields` is non-empty, [`Place::Var::id`]
    /// records both the resolved projection path and the target field's [`crate::Grade`].
    Store(Place, Expr),
    /// Evaluates an expression for its effects.
    Expr(Expr),
}

/// A storage location.
#[derive(Debug, Clone)]
pub enum Place {
    /// A local variable.
    Var {
        /// The variable name.
        name: String,
        /// Identifier for the checked projection path.
        id: ExprId,
        /// Field selectors in projection order.
        fields: Vec<String>,
        /// Location of the variable name.
        span: TextRange,
    },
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
                        Stmt::Destructure(p, _, v) => {
                            visit(v, bound, names, outer);
                            p.bindings(bound);
                        }
                        Stmt::Declare(n, _) => bound.push(n),
                        Stmt::Store(Place::Var { name, .. }, value) => {
                            record(name, bound, names);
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
            E::Field(x, _) => visit(x, bound, names, outer),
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
            E::Binary(_, a, b) => {
                visit(a, bound, names, outer);
                visit(b, bound, names, outer);
            }
            E::Loop(x) | E::Return(Some(x)) | E::Ann(x, _) | E::Unary(_, x) => {
                visit(x, bound, names, outer)
            }
            E::Unit | E::Integer { .. } | E::Bool(_) | E::Return(None) | E::Break | E::Continue => {
            }
        }
    }

    let mut bound = params.iter().map(|(n, _)| n.as_str()).collect();
    let mut names = Vec::new();
    visit(body, &mut bound, &mut names, outer);
    names
}
