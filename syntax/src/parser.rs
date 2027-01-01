use crate::event::{build, Event};
use crate::lexer::{lex, natural, Lexed, Token};
use crate::{
    Construct, Error, ErrorKind, Expected, ParseOutput, SyntaxKind, SyntaxNode, TextRange, TextSize,
};
use SyntaxKind::*;

mod expressions;
mod items;
mod statements;
mod types;

type Result<T = ()> = std::result::Result<T, Error>;

enum Root {
    File,
    Statements,
}

#[derive(Clone, Copy, Default)]
enum LineBreak {
    #[default]
    None,
    Trivia(TextRange),
    Terminator(TextRange),
}

impl LineBreak {
    fn terminate(&mut self) {
        if let Self::Trivia(span) = *self {
            *self = Self::Terminator(span);
        }
    }
}

#[derive(Clone, Copy, Default)]
struct Cursor {
    i: usize,
    raw: usize,
    prev: usize,
    open: Option<usize>,
    newline: LineBreak,
}

#[derive(Clone, Copy)]
struct Checkpoint {
    event: usize,
    cursor: Cursor,
}

struct Parser<'a> {
    depth: usize,
    errors: Vec<Error>,
    tokens: Vec<Token<'a>>,
    // Each opener links to its enclosing opener, including across speculative parses.
    parents: Vec<Option<usize>>,
    pos: Cursor,
    events: Vec<Event>,
}

fn item_start(s: SyntaxKind) -> bool {
    matches!(
        s,
        FN_KW
            | STRUCT_KW
            | ENUM_KW
            | IMPL_KW
            | TRAIT_KW
            | IMPORT_KW
            | PUB_KW
            | COPY_KW
            | LINEAR_KW
            | VIEW_KW
    )
}

fn closes(open: SyntaxKind, close: SyntaxKind) -> bool {
    matches!(
        (open, close),
        (L_PAREN, R_PAREN) | (L_BRACK, R_BRACK) | (L_BRACE, R_BRACE)
    )
}

// Keywords that read like ordinary names and start no expression or pattern.
fn reserved(s: SyntaxKind) -> bool {
    matches!(
        s,
        FROM_KW | USE_KW | WHERE_KW | IN_KW | OUT_KW | ONCE_KW | DYN_KW
    )
}

/// Parses a lossless file, reporting a nesting error at the 64-level safety limit.
pub fn parse_file(src: &str) -> ParseOutput {
    Parser::new(lex(src)).parse(Root::File)
}

/// Parses a block of statements without enclosing braces.
pub fn parse_statements(src: &str) -> ParseOutput {
    Parser::new(lex(src)).parse(Root::Statements)
}

/// Parses a REPL submission as a file of items or a block of statements. The first token
/// decides: an item keyword such as `fn` or `struct` yields a `FILE` root, anything else a
/// `BLOCK` root.
pub fn parse_submission(src: &str) -> ParseOutput {
    let parser = Parser::new(lex(src));
    let root = if item_start(parser.kind()) {
        Root::File
    } else {
        Root::Statements
    };
    parser.parse(root)
}

/// Places an independently parsed tree `offset` bytes into a larger source, because rowan
/// roots always start at zero.
///
/// The returned node has the same kind and text as `tree`, and every range in it is shifted
/// by `offset`. Its parent is a `REPL` node whose first child is whitespace padding, so
/// callers that walk ancestors see one extra node.
pub fn rebase(tree: SyntaxNode, offset: TextSize) -> SyntaxNode {
    if offset == 0.into() {
        return tree;
    }
    let kind = <crate::MutualLang as rowan::Language>::kind_to_raw;
    let padding = rowan::GreenToken::new(kind(WHITESPACE), &" ".repeat(offset.into()));
    SyntaxNode::new_root(rowan::GreenNode::new(
        kind(REPL),
        [padding.into(), tree.green().to_owned().into()],
    ))
    .first_child()
    .unwrap()
}

impl<'a> Parser<'a> {
    fn new(Lexed { tokens, errors }: Lexed<'a>) -> Self {
        let mut parser = Self {
            depth: 0,
            errors,
            parents: vec![None; tokens.len()],
            tokens,
            pos: Cursor::default(),
            events: Vec::new(),
        };
        parser.skip_trivia();
        parser
    }

    fn parse(mut self, root: Root) -> ParseOutput {
        let (kind, rule): (_, fn(&mut Self) -> Result) = match root {
            Root::File => (FILE, Self::item),
            Root::Statements => (BLOCK, Self::stmt),
        };
        while self.kind() != EOF {
            self.terminated(rule);
        }
        self.trivia();
        self.finish(0, kind);
        build(self.events, &self.tokens, self.errors)
    }

    fn terminated(&mut self, rule: fn(&mut Self) -> Result) {
        let checkpoint = self.checkpoint();
        if let Err(e) = rule(self).and_then(|()| self.end()) {
            self.recover(checkpoint, e, SEMI);
        }
    }

    fn nested<T>(&mut self, parse: impl FnOnce(&mut Self) -> Result<T>) -> Result<T> {
        if self.depth >= crate::NESTING_LIMIT {
            return Err(self.error(ErrorKind::NestingLimit));
        }
        self.depth += 1;
        let result = parse(self);
        self.depth -= 1;
        result
    }

    fn trivia(&mut self) {
        self.events
            .extend((self.pos.raw..self.pos.i).map(|_| Event::Token));
        self.pos.raw = self.pos.i;
    }

    fn mark(&mut self) -> usize {
        self.trivia();
        self.events.len()
    }

    fn finish(&mut self, start: usize, kind: SyntaxKind) {
        self.events.push(Event::Wrap(kind, start));
    }

    fn checkpoint(&mut self) -> Checkpoint {
        Checkpoint {
            event: self.mark(),
            cursor: self.pos,
        }
    }

    fn rewind(&mut self, checkpoint: Checkpoint) {
        self.events.truncate(checkpoint.event);
        self.pos = checkpoint.cursor;
    }

    fn skip_trivia(&mut self) {
        self.pos.newline = LineBreak::None;
        while self.tokens[self.pos.i].kind.is_trivia() {
            let t = &self.tokens[self.pos.i];
            if t.kind == NEWLINE && matches!(self.pos.newline, LineBreak::None) {
                self.pos.newline = LineBreak::Trivia(t.span);
            }
            self.pos.i += 1;
        }
        if self
            .pos
            .open
            .is_some_and(|i| matches!(self.tokens[i].kind, L_PAREN | L_BRACK))
        {
            self.pos.newline = LineBreak::None;
        }
    }

    fn kind(&self) -> SyntaxKind {
        if matches!(self.pos.newline, LineBreak::Terminator(_)) {
            return NEWLINE;
        }
        self.tokens[self.pos.i].kind
    }

    fn literal(&self) -> bool {
        matches!(self.kind(), INTEGER | STRING | TRUE_KW | FALSE_KW)
    }

    fn item_boundary(&self) -> bool {
        if self.kind() == FN_KW {
            return self.next() == IDENT;
        }
        item_start(self.kind())
            && (self.pos.open.is_none()
                || self.tokens[..self.pos.i]
                    .iter()
                    .rev()
                    .take_while(|t| t.kind.is_trivia())
                    .any(|t| t.kind == NEWLINE))
    }

    fn next(&self) -> SyntaxKind {
        self.tokens[self.pos.i + 1..]
            .iter()
            .find(|t| !t.kind.is_trivia())
            .map_or(EOF, |token| token.kind)
    }

    fn text(&self) -> &'a str {
        self.tokens[self.pos.i].text
    }

    // Returns the current token, reading `=>` as one token so that its diagnostic covers
    // both characters.
    fn found(&self) -> (SyntaxKind, TextRange, &'a str) {
        if let LineBreak::Terminator(span) = self.pos.newline {
            return (NEWLINE, span, "");
        }
        let token = &self.tokens[self.pos.i];
        if let Some(next) = self.tokens.get(self.pos.i + 1) {
            if token.kind == EQ && next.kind == GT {
                return (EQ, token.span.cover(next.span), "=>");
            }
        }
        if let Some(op) = self.compound() {
            let span = token.span.cover(self.tokens[self.pos.i + 1].span);
            return (op, span, op.spelling().unwrap());
        }
        (token.kind, token.span, token.text)
    }

    // Returns the compound assignment operator at the cursor. Its two tokens must touch.
    fn compound(&self) -> Option<SyntaxKind> {
        let next = self.tokens.get(self.pos.i + 1)?.kind;
        Some(match (self.kind(), next) {
            (PLUS, EQ) => PLUS_EQ,
            (MINUS, EQ) => MINUS_EQ,
            (STAR, EQ) => STAR_EQ,
            (SLASH, EQ) => SLASH_EQ,
            (PERCENT, EQ) => PERCENT_EQ,
            (AMP, EQ) => AMP_EQ,
            (PIPE, EQ) => PIPE_EQ,
            (CARET, EQ) => CARET_EQ,
            (LT, LT_EQ) => LT_LT_EQ,
            (GT, GT_EQ) => GT_GT_EQ,
            _ => return None,
        })
    }

    // Consumes two adjacent tokens as the single operator `op`.
    fn glue(&mut self, op: SyntaxKind) {
        self.trivia();
        self.pos.i += 1;
        self.consume(op, Event::Glue(op));
    }

    fn error(&self, kind: ErrorKind) -> Error {
        Error::new(kind, self.found().1)
    }

    fn unclosed(&self, i: usize) -> Error {
        let opener = &self.tokens[i];
        Error {
            related: Some(opener.span),
            ..self.error(ErrorKind::UnclosedDelimiter {
                open: opener.text.chars().next().unwrap(),
            })
        }
    }

    fn expected<T>(&self, expected: impl Into<Expected>) -> Result<T> {
        self.expected_any(vec![expected.into()])
    }

    fn expected_any<T>(&self, expected: Vec<Expected>) -> Result<T> {
        let found = self.kind();
        let closer = |s| matches!(s, R_PAREN | R_BRACK | R_BRACE);
        if found == EOF
            || self.item_boundary()
            || (closer(found)
                && expected
                    .iter()
                    .any(|e| matches!(e, Expected::Token(s) if closer(*s))))
        {
            if let Some(i) = self.pos.open {
                return Err(self.unclosed(i));
            }
        }
        if closer(found)
            && self
                .pos
                .open
                .is_none_or(|i| !closes(self.tokens[i].kind, found))
        {
            return Err(self.error(ErrorKind::UnmatchedDelimiter {
                close: self.text().chars().next().unwrap(),
            }));
        }
        let name = |e: &Expected| {
            matches!(
                e,
                Expected::Token(IDENT) | Expected::Expression | Expected::Pattern
            )
        };
        if reserved(found) && expected.iter().any(name) {
            return Err(self.error(ErrorKind::Keyword { keyword: found }));
        }
        Err(self.unexpected_any(expected))
    }

    fn unexpected(&self, expected: impl Into<Expected>) -> Error {
        self.unexpected_any(vec![expected.into()])
    }

    fn unexpected_any(&self, expected: Vec<Expected>) -> Error {
        let (found, span, text) = self.found();
        Error::unexpected(expected, found, text, span)
    }

    fn bump(&mut self) -> SyntaxKind {
        let s = self.kind();
        if let LineBreak::Terminator(span) = self.pos.newline {
            self.pos.newline = LineBreak::Trivia(span);
            return s;
        }
        if s == EOF {
            return s;
        }
        self.trivia();
        self.consume(s, Event::Token);
        s
    }

    fn consume(&mut self, s: SyntaxKind, event: Event) {
        self.events.push(event);
        match s {
            L_PAREN | L_BRACK | L_BRACE => {
                self.parents[self.pos.i] = self.pos.open;
                self.pos.open = Some(self.pos.i);
            }
            R_PAREN | R_BRACK | R_BRACE => {
                self.pos.open = self.pos.open.and_then(|i| self.parents[i])
            }
            _ => {}
        }
        self.pos.prev = self.pos.i;
        self.pos.i += 1;
        self.pos.raw = self.pos.i;
        self.skip_trivia();
        if matches!(
            s,
            IDENT
                | INTEGER
                | STRING
                | ERROR
                | TRUE_KW
                | FALSE_KW
                | R_PAREN
                | R_BRACK
                | R_BRACE
                | QUESTION
                | SELF_KW
                | RETURN_KW
                | BREAK_KW
                | CONTINUE_KW
                | UNDERSCORE
                | DOT_DOT
        ) {
            self.pos.newline.terminate();
        }
    }

    fn recover(&mut self, checkpoint: Checkpoint, error: Error, separator: SyntaxKind) {
        let pos = checkpoint.cursor;
        if self.tokens[self.pos.i].kind != ERROR || error.span != self.tokens[self.pos.i].span {
            self.events.push(Event::Error(error));
        }
        while self.kind() != EOF {
            let token = self.kind();
            if matches!(token, SEMI | R_BRACE) {
                let inner_block = std::iter::successors(self.pos.open, |&i| self.parents[i])
                    .take_while(|&i| i >= pos.i)
                    .find(|&i| self.tokens[i].kind == L_BRACE);
                if inner_block.is_none() {
                    // Keep the caller's closing brace, but consume stray file-level braces.
                    if token == SEMI {
                        self.bump();
                    } else if self.pos.i == pos.i && pos.open.is_none() {
                        self.bump();
                        self.eat(NEWLINE);
                    }
                    break;
                }
                if token == R_BRACE {
                    self.pos.open = inner_block;
                }
            } else if self.pos.open == pos.open && (token == separator || token == NEWLINE) {
                self.bump();
                break;
            }
            if self.pos.i != pos.i && self.item_boundary() {
                break;
            }
            self.bump();
        }
        if self.kind() == EOF {
            while let Some(i) = self.pos.open.filter(|&i| i >= pos.i) {
                self.events.push(Event::Error(self.unclosed(i)));
                self.pos.open = self.parents[i];
            }
        }
        self.pos.open = pos.open;
        self.finish(checkpoint.event, ERROR);
    }

    fn implicit_close(&self, end: SyntaxKind) -> bool {
        self.kind() == EOF
            && self
                .pos
                .open
                .is_some_and(|i| closes(self.tokens[i].kind, end))
    }

    fn eat(&mut self, s: SyntaxKind) -> bool {
        if self.kind() == s {
            self.bump();
            return true;
        }

        if self.implicit_close(s) {
            let i = self.pos.open.unwrap();
            self.events.push(Event::Error(self.unclosed(i)));
            self.pos.open = self.parents[i];
            return true;
        }

        false
    }

    fn need(&mut self, s: SyntaxKind) -> Result {
        if self.eat(s) {
            return Ok(());
        }
        self.expected(s)
    }

    fn end(&mut self) -> Result {
        if self.eat(NEWLINE) || self.eat(SEMI) || matches!(self.kind(), R_BRACE | EOF) {
            return Ok(());
        }
        let hint = match self.found() {
            (_, _, "=>") => Some("lambdas are written `x -> e`"),
            (EQ, ..) => Some("assign with `:=`"),
            (IDENT, _, "and" | "or") => Some("write `&&` and `||` for logical operators"),
            _ if self.tokens[self.pos.prev].text == "not" => Some("write `!` for logical negation"),
            _ => None,
        };
        self.expected(Expected::StatementEnd)
            .map_err(|e| e.with_hint(hint))
    }

    fn ident(&mut self) -> Result {
        if self.kind() != IDENT {
            return self.expected(IDENT);
        }
        self.bump();
        Ok(())
    }

    fn atom(&mut self) {
        let start = self.mark();
        self.bump();
        self.finish(start, ATOM);
    }

    fn name_atom(&mut self) -> Result {
        let start = self.mark();
        self.ident()?;
        self.finish(start, ATOM);
        Ok(())
    }

    fn path(&mut self) -> Result<bool> {
        let start = self.mark();
        self.ident()?;
        let mut single = true;
        while self.kind() == COLON_COLON && self.next() != LT {
            self.bump();
            self.ident()?;
            single = false;
        }
        self.finish(start, ATOM);
        Ok(single)
    }

    fn field(&mut self) -> Result {
        if self.kind() != INTEGER || !natural(self.tokens[self.pos.i].text) {
            return self.name_atom();
        }
        self.atom();
        Ok(())
    }

    fn list(&mut self, end: SyntaxKind, mut element: impl FnMut(&mut Self) -> Result) -> Result {
        while self.kind() != end && !self.implicit_close(end) {
            element(self)?;
            if end == GT {
                self.split_angle();
            }
            if self.eat(COMMA) {
                continue;
            }
            if end == R_BRACE {
                self.eat(NEWLINE);
            }
            self.separator(end)?;
        }
        if end == R_BRACE {
            self.eat(NEWLINE);
        }
        self.need(end)?;
        if end == GT {
            self.pos.newline.terminate();
        }
        Ok(())
    }

    // Splits a `>=` that closes type arguments into `>` and `=`, as in `x: Box<u8>= e`. With
    // `>` lexed alone, this also covers `>>=` after a nested argument list.
    fn split_angle(&mut self) {
        let i = self.pos.i;
        if self.kind() != GT_EQ {
            return;
        }
        let token = &self.tokens[i];
        let (gt, eq) = token.text.split_at(1);
        let start = token.span.start();
        let split = TextSize::of(gt);
        self.tokens[i] = Token {
            kind: GT,
            text: gt,
            span: TextRange::at(start, split),
        };
        let eq = Token {
            kind: EQ,
            text: eq,
            span: TextRange::at(start + split, TextSize::of(eq)),
        };
        self.tokens.insert(i + 1, eq);
        // An opener records its parent when it is consumed, so the new slot needs no value.
        self.parents.insert(i + 1, None);
    }

    // Rejects a list element that follows the previous one without a comma.
    fn separator(&self, end: SyntaxKind) -> Result {
        if self.kind() == end || self.implicit_close(end) {
            return Ok(());
        }
        // Advise a comma only where another element plausibly starts.
        let element = self.literal()
            || matches!(
                self.kind(),
                IDENT | SELF_KW | UNDERSCORE | AMP | STAR | MINUS | BANG
            );
        self.expected_any(vec![COMMA.into(), end.into()])
            .map_err(|e| e.with_hint(element.then_some("separate elements with `,`")))
    }

    fn angles(&mut self, element: impl FnMut(&mut Self) -> Result) -> Result {
        self.need(LT)?;
        if self.kind() == GT {
            return self.expected(Expected::AngleArgument);
        }
        self.list(GT, element)
    }

    // Grouping preserves the inner expression's place or function-type property.
    fn tuple(
        &mut self,
        annotation: bool,
        element: impl Fn(&mut Self) -> Result<bool>,
    ) -> Result<bool> {
        let start = self.mark();
        self.need(L_PAREN)?;
        if self.eat(R_PAREN) {
            self.finish(start, UNIT);
            return Ok(false);
        }
        let first = element(self)?;
        if annotation && self.eat(COLON) {
            self.ty()?;
            self.need(R_PAREN)?;
            self.finish(start, ANNOTATION);
            return Ok(false);
        }
        if self.eat(COMMA) {
            self.list(R_PAREN, |p| element(p).map(drop))?;
            self.finish(start, TUPLE);
            return Ok(false);
        }
        self.separator(R_PAREN)?;
        self.need(R_PAREN)?;
        self.finish(start, GROUP);
        Ok(first)
    }
}
