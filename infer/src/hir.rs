//! Typed syntax consumed by the checker.
use crate::IntTy;
use text_size::TextRange;

/// Identifies an expression within one module.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct ExprId(
    /// The expression index within its module.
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

/// A short-circuit Boolean operator.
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
    /// A fixed machine integer type.
    Int(IntTy),
    /// The Boolean type.
    Bool,
    /// The empty tuple type.
    Unit,
    /// A type name and its source location.
    Name(String, TextRange),
    /// An ordered tuple of component types.
    Tuple(Vec<Type>),
    /// A function domain and result.
    Arrow(Vec<Type>, Box<Type>),
    /// Type variables bound over a body.
    Forall(Vec<String>, Box<Type>),
}

#[derive(Debug)]
/// A source module ready for checking.
pub struct Module {
    /// The top-level functions in source order.
    pub functions: Vec<Function>,
}

#[derive(Debug)]
/// A function declaration with its signature and body.
pub struct Function {
    /// The source range of the function name.
    pub name_span: TextRange,
    /// The declared function name.
    pub name: String,
    /// Type parameters in declaration order.
    pub type_params: Vec<String>,
    /// Parameter names and declared types.
    pub params: Vec<(String, Type)>,
    /// The declared return type.
    pub result: Type,
    /// The function body.
    pub body: Expr,
}

#[derive(Debug)]
/// An expression with its source location and module-local identity.
pub struct Expr {
    /// A unique identifier within this module.
    pub id: ExprId,
    /// The source range in bytes.
    pub span: TextRange,
    /// The contents of this expression.
    pub kind: ExprKind,
}

#[derive(Debug)]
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
    /// A function applied to arguments.
    App(Box<Expr>, Vec<Expr>),
    /// A lambda with optionally annotated parameters.
    Lam(Vec<(String, Option<Type>)>, Box<Expr>),
    /// An expression with an explicit type.
    Ann(Box<Expr>, Type),
    /// Statements followed by an optional tail expression.
    Block(Vec<Stmt>, Option<Box<Expr>>),
    /// A conditional with an optional alternative.
    If(Box<Expr>, Box<Expr>, Option<Box<Expr>>),
    /// A condition-controlled loop.
    While(Box<Expr>, Box<Expr>),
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

#[derive(Debug)]
/// A statement in a block.
pub enum Stmt {
    /// Binds a name with a mutability flag and initializer.
    Bind(String, bool, Expr),
    /// Declares a mutable local with an explicit type.
    Declare(String, Type),
    /// Writes a value to a place.
    Store(Place, Expr),
    /// Evaluates an expression for its effects.
    Expr(Expr),
}

/// A storage location.
#[derive(Debug)]
pub enum Place {
    /// A local variable.
    Var {
        /// The variable name.
        name: String,
        /// Location of the variable name.
        span: TextRange,
    },
}
