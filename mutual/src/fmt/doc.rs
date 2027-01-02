//! Wadler-Lindig style pretty-printing IR and renderer.

use unicode_width::UnicodeWidthStr;

/// Formatting configuration following Rust (`rustfmt`) defaults.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Config {
    /// Spaces per indentation level (default: 4).
    pub indent_width: usize,
    /// Target maximum line width in columns (default: 100).
    pub max_width: usize,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            indent_width: 4,
            max_width: 100,
        }
    }
}

#[derive(Debug, Clone)]
pub(crate) enum Doc {
    Text(String),
    Line,
    SoftLine,
    HardLine,
    Indent(Box<Doc>),
    Group(Box<Doc>),
    IfBreak(Box<Doc>, Box<Doc>),
    Concat(Vec<Doc>),
}

impl Doc {
    pub(crate) fn empty() -> Self {
        Self::Concat(Vec::new())
    }

    pub(crate) fn text(s: impl Into<String>) -> Self {
        let s = s.into();
        if s.is_empty() {
            Self::empty()
        } else {
            Self::Text(s)
        }
    }

    pub(crate) fn blank_line() -> Self {
        Self::Concat(vec![Self::HardLine, Self::HardLine])
    }

    pub(crate) fn concat(mut docs: Vec<Doc>) -> Self {
        docs.retain(|d| !matches!(d, Doc::Concat(v) if v.is_empty()));
        if docs.len() == 1 {
            docs.pop().unwrap()
        } else {
            Self::Concat(docs)
        }
    }

    pub(crate) fn group(doc: Doc) -> Self {
        Self::Group(Box::new(doc))
    }

    pub(crate) fn indent(doc: Doc) -> Self {
        Self::Indent(Box::new(doc))
    }

    pub(crate) fn trailing_comma() -> Self {
        Self::IfBreak(Box::new(Self::text(",")), Box::new(Self::empty()))
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    Flat,
    Broken,
}

fn fits(mut remaining: isize, mut stack: Vec<(usize, Mode, &Doc)>) -> bool {
    while let Some((indent, mode, doc)) = stack.pop() {
        if remaining < 0 {
            return false;
        }
        match doc {
            Doc::Text(s) => remaining -= s.width() as isize,
            Doc::Line if mode == Mode::Flat => remaining -= 1,
            Doc::SoftLine if mode == Mode::Flat => {}
            Doc::Line | Doc::SoftLine => return true,
            Doc::HardLine => return mode == Mode::Broken,
            Doc::Indent(d) | Doc::Group(d) => stack.push((indent, mode, d)),
            Doc::IfBreak(b, f) => {
                stack.push((indent, mode, if mode == Mode::Flat { f } else { b }))
            }
            Doc::Concat(parts) => stack.extend(parts.iter().rev().map(|p| (indent, mode, p))),
        }
    }
    remaining >= 0
}

pub(crate) fn render(doc: &Doc, config: &Config) -> String {
    let mut out = String::new();
    let mut col = 0usize;
    let mut pending: Option<usize> = None;
    let mut stack = vec![(0usize, Mode::Broken, doc)];

    let write_str = |out: &mut String, s: &str, pending: &mut Option<usize>, col: &mut usize| {
        if let Some(n) = pending.take() {
            out.extend(std::iter::repeat_n(' ', n));
            *col = n;
        }
        out.push_str(s);
        *col += s.width();
    };

    while let Some((indent, mode, doc)) = stack.pop() {
        match doc {
            Doc::Text(s) => write_str(&mut out, s, &mut pending, &mut col),
            Doc::Line if mode == Mode::Flat => write_str(&mut out, " ", &mut pending, &mut col),
            Doc::SoftLine if mode == Mode::Flat => {}
            Doc::Line | Doc::SoftLine | Doc::HardLine => {
                out.push('\n');
                col = 0;
                pending = Some(indent);
            }
            Doc::Indent(d) => stack.push((indent + config.indent_width, mode, d)),
            Doc::Group(d) => {
                let rem = config.max_width as isize - pending.unwrap_or(col) as isize;
                let mut probe = stack.clone();
                probe.push((indent, Mode::Flat, d));
                let next = if fits(rem, probe) {
                    Mode::Flat
                } else {
                    Mode::Broken
                };
                stack.push((indent, next, d));
            }
            Doc::IfBreak(b, f) => {
                stack.push((indent, mode, if mode == Mode::Flat { f } else { b }))
            }
            Doc::Concat(parts) => stack.extend(parts.iter().rev().map(|p| (indent, mode, p))),
        }
    }
    out
}
