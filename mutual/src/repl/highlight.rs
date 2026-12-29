use rustyline::{
    completion::Completer,
    highlight::{CmdKind, Highlighter},
    hint::Hinter,
    validate::Validator,
    Helper,
};
use std::{borrow::Cow, cell::RefCell};
use tree_sitter_mutual::Highlighter as SourceHighlighter;

#[derive(Default)]
pub(super) struct MutualHighlighter {
    pub(super) pending: String,
    source: RefCell<SourceHighlighter>,
}

impl Highlighter for MutualHighlighter {
    fn highlight<'a>(&self, line: &'a str, _: usize) -> Cow<'a, str> {
        let mut highlighter = self.source.borrow_mut();
        if self.pending.is_empty() {
            return highlighter.highlight(line);
        }
        let source = format!("{}\n{line}", self.pending);
        let start = source.len() - line.len();
        match highlighter.highlight_range(&source, start..source.len()) {
            Cow::Borrowed(_) => Cow::Borrowed(line),
            Cow::Owned(text) => Cow::Owned(text),
        }
    }

    fn highlight_char(&self, _: &str, _: usize, kind: CmdKind) -> bool {
        kind != CmdKind::MoveCursor
    }
}

impl Helper for MutualHighlighter {}
impl Validator for MutualHighlighter {}
impl Completer for MutualHighlighter {
    type Candidate = String;
}
impl Hinter for MutualHighlighter {
    type Hint = String;
}
