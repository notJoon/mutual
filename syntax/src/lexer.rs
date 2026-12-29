use crate::{Error, ErrorKind, SyntaxKind, TextRange};
use SyntaxKind::*;

pub(crate) struct Token<'a> {
    pub text: &'a str,
    pub span: TextRange,
    pub kind: SyntaxKind,
}

pub(crate) fn natural(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit())
}

pub(crate) struct Lexed<'a> {
    pub tokens: Vec<Token<'a>>,
    pub errors: Vec<Error>,
}

pub(crate) fn lex(src: &str) -> Lexed<'_> {
    let mut i = 0;
    let mut tokens = Vec::new();
    let mut errors = Vec::new();
    loop {
        let rest = &src[i..];
        let span =
            |len: usize| TextRange::new(i.try_into().unwrap(), (i + len).try_into().unwrap());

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
        } else if c.is_ascii_digit() {
            (
                INTEGER,
                rest.bytes()
                    .take_while(|b| b.is_ascii_digit() || b.is_ascii_lowercase())
                    .count(),
            )
        } else if c.is_ascii_alphabetic() || c == '_' {
            let n = rest
                .bytes()
                .take_while(|b| b.is_ascii_alphanumeric() || *b == b'_')
                .count();
            (SyntaxKind::keyword(&rest[..n]), n)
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
            (GT, 1)
        } else if let Some(token) = SyntaxKind::punctuation(rest) {
            token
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
    Lexed { tokens, errors }
}
