//! Input shared by the Mutual and mini-language front ends.
#[derive(Debug, Clone, Copy, Default, Hash, PartialEq, Eq)]
pub struct Span {
    pub start: usize,
    pub end: usize,
}

#[derive(Debug, Clone)]
pub enum Type {
    Name(String),
    Tuple(Vec<Type>),
    Arrow(Vec<Type>, Box<Type>),
    Forall(Vec<String>, Box<Type>),
}

#[derive(Debug)]
pub struct Module {
    pub functions: Vec<Function>,
}

#[derive(Debug)]
pub struct Function {
    pub name_span: Span,
    pub name: String,
    pub type_params: Vec<String>,
    pub params: Vec<(String, Type)>,
    pub result: Type,
    pub body: Expr,
}

#[derive(Debug)]
pub struct Expr {
    pub span: Span,
    pub kind: ExprKind,
}

#[derive(Debug)]
pub enum ExprKind {
    Integer(String, Option<String>),
    Bool(bool),
    Unit,
    Var(String),
    App(Box<Expr>, Vec<Expr>),
    Lam(Vec<(String, Option<Type>)>, Box<Expr>),
    /// Generalizing let of the mini language.
    Let(String, Box<Expr>, Box<Expr>),
    Ann(Box<Expr>, Type),
    Block(Vec<Stmt>, Option<Box<Expr>>),
    If(Box<Expr>, Box<Expr>, Option<Box<Expr>>),
    While(Box<Expr>, Box<Expr>),
    Loop(Box<Expr>),
    Break,
    Continue,
    Return(Option<Box<Expr>>),
    Unary(String, Box<Expr>),
    Binary(String, Box<Expr>, Box<Expr>),
}

#[derive(Debug)]
pub enum Stmt {
    Bind(String, bool, Expr),
    Declare(String, Type),
    Store(Expr, Expr),
    Expr(Expr),
}

pub fn integer_type(name: &str) -> bool {
    matches!(
        name,
        "u8" | "u16"
            | "u32"
            | "u64"
            | "u128"
            | "usize"
            | "i8"
            | "i16"
            | "i32"
            | "i64"
            | "i128"
            | "isize"
    )
}
