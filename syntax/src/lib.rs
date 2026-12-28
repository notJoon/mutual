//! Parses Mutual source into lossless syntax trees and structured diagnostics.

const NESTING_LIMIT: usize = 64;

/// Provides typed views of Mutual syntax nodes.
pub mod ast;
mod event;
mod kind;
mod lexer;
mod parser;
mod sexp;
pub use kind::{MutualLang, SyntaxElement, SyntaxKind, SyntaxNode, SyntaxToken};
use rowan::GreenNode;
#[doc(hidden)]
pub use sexp::sexp;
use std::fmt;
pub use text_size::{TextRange, TextSize};

/// Maps UTF-8 byte offsets to one-based lines and character columns.
pub struct LineIndex<'a> {
    source: &'a str,
    starts: Vec<usize>,
}

impl<'a> LineIndex<'a> {
    /// Indexes the beginnings of lines in the source.
    pub fn new(source: &'a str) -> Self {
        let starts = std::iter::once(0)
            .chain(source.match_indices('\n').map(|(i, _)| i + 1))
            .collect();
        Self { source, starts }
    }

    /// Returns a one-based source line without its newline terminator.
    pub fn line_text(&self, line: usize) -> Option<&'a str> {
        let start = *self.starts.get(line.checked_sub(1)?)?;
        let end = self
            .starts
            .get(line)
            .map_or(self.source.len(), |next| next - 1);
        Some(self.source[start..end].trim_end_matches('\r'))
    }

    /// Returns the line and column at a character boundary in the indexed source.
    pub fn line_col(&self, offset: TextSize) -> (usize, usize) {
        let line = self
            .starts
            .partition_point(|&start| start <= usize::from(offset));
        (line, self.line_prefix(offset).chars().count() + 1)
    }

    /// Returns the text from the start of the line up to the offset.
    pub fn line_prefix(&self, offset: TextSize) -> &'a str {
        let before = &self.source[..usize::from(offset)];
        before.rsplit('\n').next().unwrap()
    }
}

/// Describes a token or grammatical construct expected by the parser.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Expected {
    /// Requires a particular token kind.
    Token(SyntaxKind),
    /// Requires an expression.
    Expression,
    /// Requires a type.
    Type,
    /// Requires a pattern.
    Pattern,
    /// Requires a statement terminator.
    StatementEnd,
    /// Requires an item declaration.
    Item,
    /// Requires a generic argument.
    AngleArgument,
    /// Requires a natural number for an array length.
    ArrayLength,
    /// Requires a function type.
    FunctionType,
}

impl From<SyntaxKind> for Expected {
    fn from(kind: SyntaxKind) -> Self {
        Self::Token(kind)
    }
}

fn description(kind: SyntaxKind) -> &'static str {
    match kind {
        SyntaxKind::IDENT => "name",
        SyntaxKind::INTEGER => "integer",
        SyntaxKind::STRING => "string",
        SyntaxKind::EOF => "end of file",
        SyntaxKind::NEWLINE => "line end",
        _ => kind.spelling().unwrap_or("invalid token"),
    }
}

impl fmt::Display for Expected {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Token(kind) => description(*kind),
            Self::Expression => "expression",
            Self::Type => "type",
            Self::Pattern => "pattern",
            Self::StatementEnd => "statement end",
            Self::Item => "item",
            Self::AngleArgument => "angle argument",
            Self::ArrayLength => "array length",
            Self::FunctionType => "function type",
        })
    }
}

/// Classifies a syntax diagnostic.
#[non_exhaustive]
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ErrorKind {
    /// Reports input that exceeds the syntax nesting limit.
    NestingLimit,
    /// Reports an unexpected token.
    Unexpected {
        /// Lists valid alternatives.
        expected: Vec<Expected>,
        /// Identifies the token encountered.
        found: SyntaxKind,
    },
    /// Reports a missing closing delimiter.
    UnclosedDelimiter {
        /// Identifies the opening delimiter.
        open: char,
    },
    /// Reports a chain of non-associative operators.
    NonAssociative {
        /// Identifies the second operator.
        op: SyntaxKind,
    },
    /// Reports mixed bitwise operators without grouping.
    MixedBitwise {
        /// Identifies the earlier operator.
        first: SyntaxKind,
        /// Identifies the later operator.
        second: SyntaxKind,
    },
    /// Reports an invalid assignment target.
    InvalidPlace,
    /// Reports a statement outside a function.
    TopLevelStatement,
    /// Reports an unrecognized token.
    InvalidToken,
    /// Reports a string without a closing quote.
    UnterminatedString,
}

/// Describes a parse error and its source ranges.
#[non_exhaustive]
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error {
    /// Identifies the error.
    pub kind: ErrorKind,
    /// Locates the primary error in bytes.
    pub span: TextRange,
    /// Locates a related delimiter or operator in bytes.
    pub related: Option<TextRange>,
}

impl Error {
    /// Suggests a correction when one is available.
    pub fn help(&self) -> Option<&'static str> {
        Some(match self.kind {
            ErrorKind::TopLevelStatement => {
                "move `{` onto the `fn` line or wrap the statement in a function"
            }
            ErrorKind::NonAssociative { .. } | ErrorKind::MixedBitwise { .. } => {
                "use parentheses to group the operators"
            }
            ErrorKind::InvalidPlace => ":= needs a variable, field, index, or `*` place",
            _ => return None,
        })
    }

    /// Labels the related source range when present.
    pub fn related_label(&self) -> Option<&'static str> {
        match self.kind {
            ErrorKind::NonAssociative { .. } | ErrorKind::MixedBitwise { .. } => {
                Some("previous operator here")
            }
            ErrorKind::UnclosedDelimiter { .. } => Some("opened here"),
            _ => None,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        use ErrorKind::*;
        match &self.kind {
            Unexpected { expected, found } => {
                write!(f, "expected ")?;
                for (i, alternative) in expected.iter().enumerate() {
                    if i > 0 {
                        f.write_str(" or ")?;
                    }
                    write!(f, "{alternative}")?;
                }
                write!(f, ", found {:?}", description(*found))
            }
            UnclosedDelimiter { open } => write!(f, "unclosed delimiter {open:?}"),
            NonAssociative { op } => {
                write!(f, "parentheses required before {:?}", description(*op))
            }
            MixedBitwise { first, second } => write!(
                f,
                "parentheses required to mix {:?} and {:?}",
                description(*first),
                description(*second)
            ),
            NestingLimit => f.write_str("nesting limit exceeded"),
            InvalidPlace => f.write_str("invalid assignment place"),
            TopLevelStatement => f.write_str("statement at file scope"),
            InvalidToken => f.write_str("invalid token"),
            UnterminatedString => f.write_str("unterminated string"),
        }
    }
}

impl std::error::Error for Error {}

/// Holds a lossless tree and all errors recovered during parsing.
#[derive(Debug)]
pub struct Parse {
    green: GreenNode,
    /// Lists diagnostics in source order.
    pub errors: Vec<Error>,
}

impl Parse {
    /// Borrows the immutable green tree.
    pub fn green(&self) -> &GreenNode {
        &self.green
    }

    /// Returns a syntax root even when the input contains errors.
    pub fn syntax(&self) -> SyntaxNode {
        SyntaxNode::new_root(self.green.clone())
    }

    /// Returns the root on success or the collected parse errors.
    pub fn into_result(self) -> Result<SyntaxNode, Vec<Error>> {
        if self.errors.is_empty() {
            return Ok(SyntaxNode::new_root(self.green));
        }
        Err(self.errors)
    }
}

/// Parses a lossless file, reporting a nesting error at the 64-level safety limit.
pub fn parse_file(src: &str) -> Parse {
    let (tokens, errors) = lexer::lex(src);
    parser::parse(tokens, errors)
}
