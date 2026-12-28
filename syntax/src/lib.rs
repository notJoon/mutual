mod event;
mod kind;
mod lexer;
mod parser;
mod sexp;
pub use kind::{MutualLang, SyntaxElement, SyntaxKind, SyntaxNode, SyntaxToken};
use rowan::GreenNode;
pub use sexp::sexp;
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Span {
    pub start: usize,
    pub end: usize,
}

#[derive(Debug, PartialEq, Eq)]
pub enum ErrorKind {
    Unexpected {
        expected: Vec<&'static str>,
        found: String,
    },
    UnclosedDelimiter {
        open: char,
    },
    NonAssociative {
        op: String,
    },
    MixedBitwise {
        first: String,
        second: String,
    },
    InvalidPlace,
    TopLevelStatement,
    InvalidToken,
    UnterminatedString,
}

#[derive(Debug)]
pub struct Error {
    pub kind: ErrorKind,
    pub span: Span,
    pub related: Option<Span>,
}

impl Error {
    pub fn line_col(&self, src: &str) -> (usize, usize) {
        let prefix = &src[..self.span.start];
        let line = prefix.bytes().filter(|&b| b == b'\n').count() + 1;
        let column = prefix.rsplit('\n').next().unwrap().chars().count() + 1;
        (line, column)
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        use ErrorKind::*;
        match &self.kind {
            Unexpected { expected, found } => {
                write!(f, "expected {}, found {found:?}", expected.join(" or "))
            }
            UnclosedDelimiter { open } => write!(f, "unclosed delimiter {open:?}"),
            NonAssociative { op } => write!(f, "parentheses required before {op:?}"),
            MixedBitwise { first, second } => {
                write!(f, "parentheses required to mix {first:?} and {second:?}")
            }
            InvalidPlace => f.write_str("invalid assignment place"),
            TopLevelStatement => f.write_str("statement at file scope"),
            InvalidToken => f.write_str("invalid token"),
            UnterminatedString => f.write_str("unterminated string"),
        }
    }
}
impl std::error::Error for Error {}

#[derive(Debug)]
pub struct Parse {
    pub green: GreenNode,
    pub errors: Vec<Error>,
}

impl Parse {
    pub fn syntax(&self) -> SyntaxNode {
        SyntaxNode::new_root(self.green.clone())
    }

    pub fn ok(self) -> Result<SyntaxNode, Vec<Error>> {
        if self.errors.is_empty() {
            return Ok(SyntaxNode::new_root(self.green));
        }
        Err(self.errors)
    }
}

pub fn parse_file(src: &str) -> Parse {
    let (tokens, errors) = lexer::lex(src);
    parser::parse(tokens, errors)
}
