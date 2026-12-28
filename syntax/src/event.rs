use crate::{lexer::Token, Error, MutualLang, Parse, SyntaxKind};
use rowan::{GreenNodeBuilder, Language};

pub(crate) enum Event {
    // The event index marks the first child, before a Pratt parent was known.
    Wrap(SyntaxKind, usize),
    Token,
    Shift(SyntaxKind),
    Error(Error),
}

pub(crate) fn build(events: Vec<Event>, tokens: &[Token<'_>], mut errors: Vec<Error>) -> Parse {
    let mut builder = GreenNodeBuilder::new();
    let mut checkpoints = Vec::with_capacity(events.len());
    let mut tokens = tokens.iter();
    for event in events {
        checkpoints.push(builder.checkpoint());
        match event {
            Event::Wrap(kind, at) => {
                builder.start_node_at(checkpoints[at], MutualLang::kind_to_raw(kind));
                builder.finish_node();
            }
            Event::Shift(kind) => {
                tokens.next().unwrap();
                tokens.next().unwrap();
                builder.token(MutualLang::kind_to_raw(kind), kind.spelling().unwrap());
            }
            Event::Token => {
                let token = tokens.next().unwrap();
                builder.token(MutualLang::kind_to_raw(token.kind), token.text);
            }
            Event::Error(error) => errors.push(error),
        }
    }
    debug_assert_eq!(tokens.next().unwrap().kind, SyntaxKind::EOF);
    errors.sort_by_key(|e| e.span.start());
    errors.dedup_by(|a, b| a.span == b.span && a.related == b.related && a.kind == b.kind);
    Parse {
        green: builder.finish(),
        errors,
    }
}
