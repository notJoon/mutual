use crate::{lexer::Token, Error, MutualLang, Parse, SyntaxKind, TextRange};
use rowan::{GreenNodeBuilder, Language};

pub(crate) enum Event {
    // The event index marks the first child, before a Pratt parent was known.
    Wrap(SyntaxKind, usize),
    FlatError(usize),
    OmitWrap,
    Token,
    FirstAmp,
    SecondAmp,
    Shift(SyntaxKind),
    Error(Error),
}

pub(crate) fn build(mut events: Vec<Event>, tokens: &[Token<'_>], mut errors: Vec<Error>) -> Parse {
    // Postfix and Pratt loops build nested nodes without nesting parser calls.
    // Walk parents first and flatten just the subtree that crosses the limit.
    let mut ancestors = Vec::new();
    for i in (0..events.len()).rev() {
        while ancestors.last().is_some_and(|&start| start > i) {
            ancestors.pop();
        }
        let Event::Wrap(_, start) = events[i] else {
            continue;
        };
        if ancestors.len() + 1 < crate::NESTING_LIMIT {
            ancestors.push(start);
            continue;
        }
        events[i] = Event::FlatError(start);
        for event in &mut events[start..i] {
            if matches!(event, Event::Wrap(..)) {
                *event = Event::OmitWrap;
            }
        }
    }
    let mut builder = GreenNodeBuilder::new();
    let mut checkpoints = Vec::with_capacity(events.len());
    let mut tokens = tokens.iter();
    for event in events {
        let offset = tokens.as_slice()[0].span.start()
            + crate::TextSize::from(u32::from(matches!(event, Event::SecondAmp)));
        checkpoints.push((builder.checkpoint(), offset));
        match event {
            Event::Wrap(kind, at) => {
                builder.start_node_at(checkpoints[at].0, MutualLang::kind_to_raw(kind));
                builder.finish_node();
            }
            Event::FlatError(at) => {
                let (checkpoint, start) = checkpoints[at];
                errors.push(Error {
                    kind: crate::ErrorKind::NestingLimit,
                    span: TextRange::new(start, offset),
                    related: None,
                });
                builder.start_node_at(checkpoint, MutualLang::kind_to_raw(SyntaxKind::ERROR));
                builder.finish_node();
            }
            Event::OmitWrap => {}
            Event::FirstAmp | Event::SecondAmp => {
                if matches!(event, Event::SecondAmp) {
                    tokens.next().unwrap();
                }
                builder.token(MutualLang::kind_to_raw(SyntaxKind::AMP), "&");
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
