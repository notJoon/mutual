//! Parses Mutual source into lossless syntax trees and structured diagnostics.

const NESTING_LIMIT: usize = 64;
// A byte order mark is trivia at the start of a file and takes no column.
const BOM: char = '\u{feff}';

/// Provides typed views of Mutual syntax nodes.
pub mod ast;
mod event;
mod kind;
mod lexer;
mod parser;
pub use parser::{parse_file, parse_statements, parse_submission, rebase};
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

    /// Returns a one-based source line without its newline terminator or byte order mark.
    pub fn line_text(&self, line: usize) -> Option<&'a str> {
        let start = *self.starts.get(line.checked_sub(1)?)?;
        let end = self
            .starts
            .get(line)
            .map_or(self.source.len(), |next| next - 1);
        Some(
            self.source[start..end]
                .trim_end_matches('\r')
                .trim_start_matches(BOM),
        )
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
        before.rsplit('\n').next().unwrap().trim_start_matches(BOM)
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
        SyntaxKind::IDENT => "a name",
        SyntaxKind::INTEGER => "an integer",
        SyntaxKind::STRING => "a string",
        SyntaxKind::EOF => "end of file",
        SyntaxKind::NEWLINE => "end of line",
        _ => "an invalid token",
    }
}

impl fmt::Display for Expected {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Token(kind) => match kind.spelling() {
                Some(spelling) => return write!(f, "`{spelling}`"),
                None => description(*kind),
            },
            Self::Expression => "an expression",
            Self::Type => "a type",
            Self::Pattern => "a pattern",
            Self::StatementEnd => "`;` or end of line",
            Self::Item => "an item",
            Self::AngleArgument => "a generic argument",
            Self::ArrayLength => "an array length",
            Self::FunctionType => "a function type",
        })
    }
}

/// Names a construct the parser recognizes but the language does not support.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Construct {
    /// Reports a `let` binding.
    Let,
    /// Reports a `const` item.
    Const,
    /// Reports a `use` declaration.
    Use,
    /// Reports `++`.
    Increment,
    /// Reports a literal such as `1.5`.
    Float,
    /// Reports a literal such as `'a'`.
    Char,
    /// Reports a `/* */` comment.
    BlockComment,
    /// Reports a name with non-ASCII characters.
    NonAsciiName,
}

impl fmt::Display for Construct {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Let => "bindings are written without `let`",
            Self::Const => "`const` items are not supported",
            Self::Use => "`use` declarations are not supported",
            Self::Increment => "increment operators are not supported",
            Self::Float => "floating-point literals are not supported",
            Self::Char => "character literals are not supported",
            Self::BlockComment => "block comments are not supported",
            Self::NonAsciiName => "non-ASCII names are not supported",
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
    /// Reports a closing delimiter without an opening one.
    UnmatchedDelimiter {
        /// Identifies the closing delimiter.
        close: char,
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
    InvalidPlace {
        /// Identifies the assignment operator, `:=` or a compound one.
        op: SyntaxKind,
    },
    /// Reports a statement outside a function.
    TopLevelStatement,
    /// Reports an item declared inside a function body.
    ItemInFunction,
    /// Reports a keyword used as a name.
    Keyword {
        /// Identifies the keyword.
        keyword: SyntaxKind,
    },
    /// Reports an unsupported construct.
    Unsupported(Construct),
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
    hint: Option<&'static str>,
    // The found token's source text lives here rather than in `ErrorKind`, which callers
    // embed in their own diagnostics and should stay small.
    text: Box<str>,
}

impl Error {
    pub(crate) fn new(kind: ErrorKind, span: TextRange) -> Self {
        Self {
            kind,
            span,
            related: None,
            hint: None,
            text: Box::default(),
        }
    }

    pub(crate) fn unexpected(
        expected: Vec<Expected>,
        found: SyntaxKind,
        text: &str,
        span: TextRange,
    ) -> Self {
        Self {
            text: text.into(),
            ..Self::new(ErrorKind::Unexpected { expected, found }, span)
        }
    }

    pub(crate) fn hint(mut self, hint: &'static str) -> Self {
        self.hint = Some(hint);
        self
    }

    // Context advice refines only unexpected-token errors. A delimiter or keyword error
    // raised at the same place keeps its own wording.
    pub(crate) fn with_hint(mut self, hint: Option<&'static str>) -> Self {
        if matches!(self.kind, ErrorKind::Unexpected { .. }) {
            self.hint = hint.or(self.hint);
        }
        self
    }

    /// Suggests a correction when one is available.
    pub fn help(&self) -> Option<&'static str> {
        if self.hint.is_some() {
            return self.hint;
        }
        Some(match self.kind {
            ErrorKind::NonAssociative { .. } | ErrorKind::MixedBitwise { .. } => {
                "use parentheses to group the operators"
            }
            ErrorKind::InvalidPlace { op } => place_help(op),
            ErrorKind::NestingLimit => "split the code with intermediate bindings or functions",
            ErrorKind::ItemInFunction => "move the declaration out of the function",
            ErrorKind::Unsupported(Construct::Let) => {
                "write `x = 1`, or `mut x = 1` for a mutable binding"
            }
            ErrorKind::Unsupported(Construct::Increment) => "write `x += 1`",
            ErrorKind::Unsupported(Construct::BlockComment) => "use `//` line comments",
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

macro_rules! place_help {
    ($op:expr, $($kind:ident => $spelling:literal),+ $(,)?) => {
        match $op {
            $(SyntaxKind::$kind => concat!(
                "`", $spelling, "` needs a variable, field, index, or `*` place"
            ),)+
            _ => "assignment needs a variable, field, index, or `*` place",
        }
    };
}

fn place_help(op: SyntaxKind) -> &'static str {
    place_help!(
        op,
        COLON_EQ => ":=",
        PLUS_EQ => "+=",
        MINUS_EQ => "-=",
        STAR_EQ => "*=",
        SLASH_EQ => "/=",
        PERCENT_EQ => "%=",
        AMP_EQ => "&=",
        PIPE_EQ => "|=",
        CARET_EQ => "^=",
        LT_LT_EQ => "<<=",
        GT_GT_EQ => ">>=",
    )
}

fn spelling(kind: SyntaxKind) -> &'static str {
    kind.spelling().unwrap_or_default()
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        use ErrorKind::*;
        match &self.kind {
            Unexpected { expected, found } => {
                f.write_str("expected ")?;
                for (i, alternative) in expected.iter().enumerate() {
                    if i > 0 {
                        f.write_str(if i + 1 < expected.len() { ", " } else { " or " })?;
                    }
                    write!(f, "{alternative}")?;
                }
                match found {
                    SyntaxKind::NEWLINE | SyntaxKind::EOF => {
                        write!(f, ", found {}", description(*found))
                    }
                    _ => write!(f, ", found `{}`", self.text),
                }
            }
            UnclosedDelimiter { open } => write!(f, "unclosed delimiter `{open}`"),
            UnmatchedDelimiter { close } => write!(f, "unmatched `{close}`"),
            NonAssociative { op } => {
                write!(f, "parentheses required before `{}`", spelling(*op))
            }
            MixedBitwise { first, second } => write!(
                f,
                "parentheses required to mix `{}` and `{}`",
                spelling(*first),
                spelling(*second)
            ),
            NestingLimit => write!(
                f,
                "nesting exceeds the limit of {} levels",
                crate::NESTING_LIMIT
            ),
            InvalidPlace { .. } => f.write_str("invalid assignment place"),
            TopLevelStatement => f.write_str("statements must be inside a function"),
            ItemInFunction => f.write_str("items cannot be declared inside a function"),
            Keyword { keyword } => write!(f, "`{}` is a keyword", spelling(*keyword)),
            Unsupported(construct) => write!(f, "{construct}"),
            InvalidToken => f.write_str("invalid token"),
            UnterminatedString => f.write_str("unterminated string"),
        }
    }
}

impl std::error::Error for Error {}

/// Holds a lossless tree and all errors recovered during parsing.
#[derive(Debug)]
pub struct ParseOutput {
    green: GreenNode,
    /// Lists diagnostics in source order.
    pub errors: Vec<Error>,
}

impl ParseOutput {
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
