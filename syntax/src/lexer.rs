use crate::{Error, ErrorKind, Span, SyntaxKind};
use SyntaxKind::*;

pub(crate) struct Token<'a> {
    pub text: &'a str,
    pub span: Span,
    pub kind: SyntaxKind,
}
const KEYWORDS: &[&str] = &[
    "import", "pub", "fn", "struct", "enum", "impl", "for", "trait", "copy", "linear", "view",
    "self", "mut", "out", "from", "use", "where", "forall", "once", "dyn", "return", "break",
    "continue", "true", "false", "if", "else", "match", "in", "while", "loop", "unsafe", "_",
];

pub fn natural(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit())
}

pub(crate) fn lex(src: &str) -> (Vec<Token<'_>>, Vec<Error>) {
    let mut i = 0;
    let mut tokens = Vec::new();
    let mut errors = Vec::new();
    loop {
        let rest = &src[i..];
        let span = |len| Span {
            start: i,
            end: i + len,
        };

        let mut invalid = |reason, len| {
            errors.push(Error {
                kind: reason,
                span: span(len),
                related: None,
            });
            (ERROR, len)
        };

        let Some(c) = rest.chars().next() else {
            tokens.push(Token {
                kind: EOF,
                text: "",
                span: span(0),
            });
            break;
        };

        let (kind, len) = if c == '\n' {
            (NEWLINE, 1)
        } else if c.is_whitespace() {
            (
                WHITESPACE,
                rest.find(|ch: char| ch == '\n' || !ch.is_whitespace())
                    .unwrap_or(rest.len()),
            )
        } else if rest.starts_with("//") {
            (COMMENT, rest.find('\n').unwrap_or(rest.len()))
        } else if c.is_ascii_alphanumeric() || c == '_' {
            let n = rest
                .bytes()
                .take_while(|b| b.is_ascii_alphanumeric() || *b == b'_')
                .count();
            if c.is_ascii_digit() {
                let suffix = rest[..n].trim_start_matches(|c: char| c.is_ascii_digit());
                if !suffix.is_empty()
                    && !suffix
                        .strip_prefix(['i', 'u'])
                        .is_some_and(|w| matches!(w, "8" | "16" | "32" | "64" | "128" | "size"))
                {
                    invalid(ErrorKind::InvalidToken, n)
                } else {
                    (INTEGER, n)
                }
            } else if KEYWORDS.contains(&&rest[..n]) {
                (KEYWORD, n)
            } else {
                (IDENT, n)
            }
        } else if c == '"' {
            let mut escaped = false;
            let end = rest[1..].char_indices().find(|(_, ch)| {
                if *ch == '\n' || *ch == '\r' {
                    return true;
                }
                if escaped {
                    escaped = false;
                    return false;
                }
                escaped = *ch == '\\';
                *ch == '"'
            });
            match end {
                Some((pos, '"')) => (STRING, pos + 2),
                end => invalid(
                    ErrorKind::UnterminatedString,
                    end.map_or(rest.len(), |(pos, _)| pos + 1),
                ),
            }
        } else if rest.starts_with(">==") {
            // A generic close can be immediately followed by equality.
            (PUNCT, 1)
        } else if let Some(op) = [
            "::", ":=", "->", "..", "+%", "-%", "*%", "+|", "-|", "<=", ">=", "==", "!=", "&&",
            "||",
        ]
        .into_iter()
        .find(|op| rest.starts_with(op))
        {
            (PUNCT, op.len())
        } else if "()[]{}.,:;?=+-*/%<>!&|^".contains(c) {
            (PUNCT, 1)
        } else {
            invalid(ErrorKind::InvalidToken, c.len_utf8())
        };
        tokens.push(Token {
            kind,
            text: &rest[..len],
            span: span(len),
        });
        i += len;
    }
    (tokens, errors)
}
