use crate::{Construct, Error, ErrorKind, SyntaxKind, TextRange};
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

fn word_len(s: &str) -> usize {
    s.find(|c: char| !c.is_alphanumeric() && c != '_')
        .unwrap_or(s.len())
}

// Characters that start no token, so a run of them is reported once.
fn unknown(s: &str) -> bool {
    s.chars().next().is_some_and(|c| {
        !(c.is_whitespace() || c.is_alphanumeric() || matches!(c, '_' | '"' | '\''))
            && SyntaxKind::punctuation(s).is_none()
    })
}

pub(crate) fn lex(src: &str) -> Lexed<'_> {
    let mut i = 0;
    let mut tokens: Vec<Token<'_>> = Vec::new();
    let mut errors = Vec::new();
    loop {
        let rest = &src[i..];
        let span =
            |len: usize| TextRange::new(i.try_into().unwrap(), (i + len).try_into().unwrap());

        let mut invalid = |kind, len, recovered| {
            let mut error = Error::new(kind, span(len));
            if rest.starts_with('#') {
                error = error.hint("use `//` for comments");
            }
            errors.push(error);
            (recovered, len)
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
        } else if c.is_whitespace() || (i == 0 && c == crate::BOM) {
            (
                WHITESPACE,
                rest.find(|ch: char| ch == '\n' || !ch.is_whitespace())
                    .unwrap_or(rest.len())
                    .max(c.len_utf8()),
            )
        } else if rest.starts_with("//") {
            (COMMENT, rest.find('\n').unwrap_or(rest.len()))
        } else if rest.starts_with("/*") {
            let len = rest.find("*/").map_or(rest.len(), |end| end + 2);
            invalid(
                ErrorKind::Unsupported(Construct::BlockComment),
                len,
                COMMENT,
            )
        } else if c.is_ascii_digit() {
            let digits = |s: &str| {
                s.bytes()
                    .take_while(|b| b.is_ascii_digit() || b.is_ascii_lowercase())
                    .count()
            };
            let n = digits(rest);
            let after_dot = tokens
                .iter()
                .rev()
                .find(|t| !t.kind.is_trivia())
                .is_some_and(|t| t.kind == DOT);
            let fraction = rest[n..]
                .strip_prefix('.')
                .filter(|s| !after_dot && s.starts_with(|ch: char| ch.is_ascii_digit()));
            match fraction {
                Some(fraction) => invalid(
                    ErrorKind::Unsupported(Construct::Float),
                    n + 1 + digits(fraction),
                    ERROR,
                ),
                None => (INTEGER, n),
            }
        } else if c.is_alphabetic() || c == '_' {
            let n = word_len(rest);
            if rest[..n].is_ascii() {
                (SyntaxKind::keyword(&rest[..n]), n)
            } else {
                invalid(ErrorKind::Unsupported(Construct::NonAsciiName), n, ERROR)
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
                    ERROR,
                ),
            }
        } else if let Some(end) = rest.strip_prefix('\'').and_then(|s| {
            s.find(['\'', '\n'])
                .filter(|&end| s[end..].starts_with('\''))
        }) {
            invalid(ErrorKind::Unsupported(Construct::Char), end + 2, ERROR)
        } else if rest.starts_with(">==") {
            // A generic close can be immediately followed by equality.
            (GT, 1)
        } else if let Some(token) = SyntaxKind::punctuation(rest) {
            token
        } else {
            let len = rest
                .char_indices()
                .skip(1)
                .find(|&(at, _)| !unknown(&rest[at..]))
                .map_or(rest.len(), |(at, _)| at);
            invalid(ErrorKind::InvalidToken, len, ERROR)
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
