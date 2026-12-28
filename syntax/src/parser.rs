use crate::event::{build, Event};
use crate::lexer::{natural, Token};
use crate::{Error, ErrorKind, Expected, Parse, SyntaxKind, TextRange};
use SyntaxKind::*;

type Result<T = ()> = std::result::Result<T, Error>;

#[derive(Clone, Copy, Default)]
struct Cursor {
    i: usize,
    raw: usize,
    prev: usize,
    open: Option<usize>,
    newline: Option<TextRange>,
    asi: bool,
}

struct Parser<'a> {
    depth: usize,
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

pub(crate) fn parse(tokens: Vec<Token<'_>>, errors: Vec<Error>) -> Parse {
    let mut p = Parser {
        depth: 0,
        parents: vec![None; tokens.len()],
        tokens,
        pos: Cursor::default(),
        events: Vec::new(),
    };
    p.skip_trivia();
    while p.kind() != EOF {
        let start = p.mark();
        let pos = p.pos;
        let result = if item_start(p.kind()) {
            p.item().and_then(|()| p.end())
        } else {
            Err(p.error(ErrorKind::TopLevelStatement))
        };
        if let Err(e) = result {
            p.recover(start, pos, e, SEMI);
        }
    }
    p.trivia();
    p.finish(0, FILE);
    build(p.events, &p.tokens, errors)
}

impl<'a> Parser<'a> {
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

    fn rewind(&mut self, mark: usize, pos: Cursor) {
        self.events.truncate(mark);
        self.pos = pos;
    }

    fn skip_trivia(&mut self) {
        self.pos.newline = None;
        while self.tokens[self.pos.i].kind.is_trivia() {
            let t = &self.tokens[self.pos.i];
            if t.kind == NEWLINE {
                self.pos.newline.get_or_insert(t.span);
            }
            self.pos.i += 1;
        }
        if self
            .pos
            .open
            .is_some_and(|i| matches!(self.tokens[i].kind, L_PAREN | L_BRACK))
        {
            self.pos.newline = None;
        }
    }

    fn kind(&self) -> SyntaxKind {
        if self.pos.asi {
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

    fn error(&self, kind: ErrorKind) -> Error {
        Error {
            kind,
            span: if self.pos.asi {
                self.pos.newline.unwrap()
            } else {
                self.tokens[self.pos.i].span
            },
            related: None,
        }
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
        let expected = expected.into();
        let found = self.kind();
        if found == EOF
            || self.item_boundary()
            || (matches!(found, R_PAREN | R_BRACK | R_BRACE)
                && matches!(expected, Expected::Token(R_PAREN | R_BRACK | R_BRACE)))
        {
            if let Some(i) = self.pos.open {
                return Err(self.unclosed(i));
            }
        }
        Err(self.unexpected(expected))
    }

    fn unexpected(&self, expected: impl Into<Expected>) -> Error {
        self.error(ErrorKind::Unexpected {
            expected: vec![expected.into()],
            found: self.kind(),
        })
    }

    fn bump(&mut self) -> SyntaxKind {
        let s = self.kind();
        if self.pos.asi {
            self.pos.asi = false;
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
        self.pos.asi = self.pos.newline.is_some()
            && matches!(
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
            );
    }

    fn recover(&mut self, start: usize, pos: Cursor, error: Error, separator: SyntaxKind) {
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
                    if token == SEMI || (self.pos.i == pos.i && pos.open.is_none()) {
                        self.bump();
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
        self.finish(start, ERROR);
    }

    fn implicit_close(&self, end: SyntaxKind) -> bool {
        self.kind() == EOF
            && self.pos.open.is_some_and(|i| {
                matches!(
                    (self.tokens[i].kind, end),
                    (L_PAREN, R_PAREN) | (L_BRACK, R_BRACK) | (L_BRACE, R_BRACE)
                )
            })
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
        self.expected(Expected::StatementEnd)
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
            if !self.eat(COMMA) {
                break;
            }
        }
        if end == R_BRACE {
            self.eat(NEWLINE);
        }
        self.need(end)?;
        if end == GT {
            self.pos.asi = self.pos.newline.is_some();
        }
        Ok(())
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
        self.need(R_PAREN)?;
        self.finish(start, GROUP);
        Ok(first)
    }

    fn item(&mut self) -> Result {
        let start = self.mark();
        let public = self.eat(PUB_KW);
        self.item_body()?;
        if public {
            self.finish(start, PUB_ITEM);
        }
        Ok(())
    }

    fn item_body(&mut self) -> Result {
        let start = self.mark();
        let kind = match self.kind() {
            IMPORT_KW => {
                self.bump();
                self.path()?;
                IMPORT
            }
            FN_KW => return self.function(),
            IMPL_KW => {
                self.bump();
                self.ty()?;
                let target = self.mark();
                if self.eat(FOR_KW) {
                    self.ty()?;
                    self.finish(target, FOR_TYPE);
                }
                self.methods()?;
                IMPL
            }
            TRAIT_KW => {
                self.bump();
                self.header()?;
                self.methods()?;
                TRAIT
            }
            _ => {
                if matches!(self.kind(), COPY_KW | LINEAR_KW) {
                    self.atom();
                }
                if self.kind() == VIEW_KW {
                    self.atom();
                }
                let kind = match self.kind() {
                    STRUCT_KW => STRUCT,
                    ENUM_KW => ENUM,
                    _ => return self.expected(Expected::Item),
                };
                self.bump();
                self.header()?;
                self.need(L_BRACE)?;
                self.list(R_BRACE, |p| {
                    if kind == STRUCT {
                        return p.constraint();
                    }
                    let variant = p.mark();
                    p.name_atom()?;
                    if p.eat(L_PAREN) {
                        p.list(R_PAREN, |p| p.ty().map(drop))?;
                        p.finish(variant, APPLY);
                    }
                    Ok(())
                })?;
                kind
            }
        };
        self.finish(start, kind);
        Ok(())
    }

    fn methods(&mut self) -> Result {
        self.need(L_BRACE)?;
        while !self.eat(R_BRACE) {
            if self.kind() == EOF
                || (item_start(self.kind()) && !matches!(self.kind(), FN_KW | PUB_KW))
            {
                return self.expected(R_BRACE);
            }
            let start = self.mark();
            let pos = self.pos;
            let public = self.eat(PUB_KW);
            let result = self.function().and_then(|()| {
                if public {
                    self.finish(start, PUB_ITEM);
                }
                self.end()
            });
            if let Err(e) = result {
                self.recover(start, pos, e, SEMI);
            }
        }
        Ok(())
    }

    fn header(&mut self) -> Result {
        self.name_atom()?;
        if self.kind() == LT {
            let start = self.mark();
            self.angles(Self::maybe_typed_name)?;
            self.finish(start, GENERICS);
        }
        Ok(())
    }

    fn maybe_typed_name(&mut self) -> Result {
        let start = self.mark();
        self.name_atom()?;
        if self.eat(COLON) {
            self.ty()?;
            self.finish(start, CONSTRAINT);
        }
        Ok(())
    }

    fn constraint(&mut self) -> Result {
        let start = self.mark();
        self.name_atom()?;
        self.need(COLON)?;
        self.ty()?;
        self.finish(start, CONSTRAINT);
        Ok(())
    }

    fn function(&mut self) -> Result {
        let start = self.mark();
        self.need(FN_KW)?;
        self.header()?;
        let params = self.mark();
        self.need(L_PAREN)?;
        self.list(R_PAREN, |p| {
            let group = p.mark();
            if p.eat(AMP) {
                p.eat(MUT_KW);
                if p.kind() != SELF_KW {
                    return p.expected(SELF_KW);
                }
                p.atom();
                p.finish(group, PREFIX);
            } else if p.kind() == SELF_KW {
                p.atom();
            } else {
                p.name_atom()?;
                while p.eat(COMMA) {
                    p.name_atom()?;
                }
                p.need(COLON)?;
                p.ty()?;
                p.finish(group, PARAM_GROUP);
            }
            Ok(())
        })?;
        self.finish(params, PARAMS);
        if self.kind() == THIN_ARROW {
            let ret = self.mark();
            self.bump();
            self.ty()?;
            self.finish(ret, RET);
        }
        if self.kind() == FROM_KW {
            let from = self.mark();
            self.bump();
            self.source()?;
            while self.eat(COMMA) {
                self.source()?;
            }
            self.finish(from, FROM);
        }
        if self.kind() == USE_KW {
            let uses = self.mark();
            self.bump();
            self.need(L_PAREN)?;
            loop {
                let slot = self.mark();
                self.slot_name()?;
                self.need(COLON)?;
                loop {
                    let access = self.mark();
                    let mutable = self.eat(MUT_KW);
                    self.source()?;
                    if mutable {
                        self.finish(access, MODE);
                    }
                    if self.kind() == R_PAREN || self.implicit_close(R_PAREN) {
                        break;
                    }
                    self.need(COMMA)?;
                    if self.next() == COLON {
                        break;
                    }
                }
                self.finish(slot, SLOT);
                if self.eat(R_PAREN) {
                    break;
                }
            }
            self.finish(uses, USE);
        }
        if self.kind() == WHERE_KW {
            let clause = self.mark();
            self.bump();
            self.constraint()?;
            while self.eat(COMMA) {
                self.constraint()?;
            }
            self.finish(clause, WHERE);
        }
        if self.kind() == L_BRACE {
            self.block()?;
        }
        self.finish(start, FN_DEF);
        Ok(())
    }

    fn slot_name(&mut self) -> Result {
        if self.kind() == SELF_KW {
            self.atom();
            return Ok(());
        }
        self.name_atom()
    }

    fn source(&mut self) -> Result {
        let start = self.mark();
        self.slot_name()?;
        while self.eat(DOT) {
            self.field()?;
            self.finish(start, FIELD);
        }
        Ok(())
    }

    fn ty(&mut self) -> Result<bool> {
        self.nested(Self::ty_inner)
    }

    fn ty_inner(&mut self) -> Result<bool> {
        let start = self.mark();
        if self.eat(FORALL_KW) {
            self.name_atom()?;
            while !self.eat(DOT) {
                self.name_atom()?;
            }
            let function = self.ty()?;
            self.finish(start, FORALL);
            return Ok(function);
        }
        let mode = matches!(self.kind(), MUT_KW | ONCE_KW);
        if mode {
            self.bump();
        }
        let arrow = self.mark();
        let function = self.base_ty()?;
        if self.eat(THIN_ARROW) {
            self.ty()?;
            self.finish(arrow, ARROW);
            if mode {
                self.finish(start, MODE);
            }
            return Ok(true);
        }
        if mode {
            return self.expected(THIN_ARROW);
        }
        Ok(function)
    }

    fn borrow(&mut self) {
        if !self.eat(MUT_KW) {
            self.eat(OUT_KW);
        }
    }

    fn borrow_operand(&mut self, operand: fn(&mut Self) -> Result<bool>) -> Result {
        let inner = if self.kind() == AMP_AMP {
            self.events.push(Event::FirstAmp);
            let inner = self.events.len();
            self.consume(AMP_AMP, Event::SecondAmp);
            Some(inner)
        } else {
            self.bump();
            None
        };
        self.borrow();
        self.nested(operand)?;
        if let Some(inner) = inner {
            self.finish(inner, PREFIX);
        }
        Ok(())
    }

    fn base_ty(&mut self) -> Result<bool> {
        let start = self.mark();
        let kind = match self.kind() {
            AMP | AMP_AMP => {
                self.borrow_operand(Self::base_ty)?;
                PREFIX
            }
            L_PAREN => return self.tuple(false, Self::ty),
            L_BRACK => {
                self.bump();
                self.ty()?;
                if self.eat(SEMI) {
                    if self.kind() != INTEGER || !natural(self.tokens[self.pos.i].text) {
                        return self.expected(Expected::ArrayLength);
                    }
                    self.atom();
                }
                self.need(R_BRACK)?;
                ARRAY_TYPE
            }
            DYN_KW | FN_KW => {
                let kind = if self.bump() == FN_KW {
                    FN_TYPE
                } else {
                    DYN_TYPE
                };
                self.need(L_PAREN)?;
                if !self.ty()? {
                    return self.expected(Expected::FunctionType);
                }
                self.need(R_PAREN)?;
                kind
            }
            _ => {
                if self.kind() != IDENT {
                    return self.expected(Expected::Type);
                }
                self.path()?;
                if self.kind() != LT {
                    return Ok(false);
                }
                self.angles(|p| p.ty().map(drop))?;
                APPLY
            }
        };
        self.finish(start, kind);
        Ok(false)
    }

    fn block(&mut self) -> Result {
        let block = self.mark();
        self.need(L_BRACE)?;
        while !self.eat(R_BRACE) {
            if self.kind() == EOF || self.item_boundary() {
                return self.expected(R_BRACE);
            }
            let start = self.mark();
            let pos = self.pos;
            if let Err(e) = self.stmt().and_then(|()| self.end()) {
                self.recover(start, pos, e, SEMI);
            }
        }
        self.finish(block, BLOCK);
        Ok(())
    }

    fn stmt(&mut self) -> Result {
        let start = self.mark();
        let kind = match self.kind() {
            RETURN_KW => {
                self.bump();
                if !matches!(self.kind(), EOF | R_BRACE | NEWLINE | SEMI) {
                    self.expr()?;
                }
                RETURN
            }
            BREAK_KW => {
                self.bump();
                BREAK
            }
            CONTINUE_KW => {
                self.bump();
                CONTINUE
            }
            MUT_KW => {
                self.bump();
                self.name_atom()?;
                if self.eat(COLON) {
                    self.ty()?;
                    MUT_DECL
                } else {
                    self.need(EQ)?;
                    self.expr()?;
                    MUT_BIND
                }
            }
            _ => {
                let pos = self.pos;
                let binding_candidate = match self.kind() {
                    L_PAREN => true,
                    MINUS => self.next() == INTEGER,
                    _ if self.kind() == IDENT => matches!(self.next(), EQ | COLON_COLON | L_PAREN),
                    token => (token == UNDERSCORE || self.literal()) && self.next() == EQ,
                };
                if binding_candidate {
                    if self.pattern().is_ok() && self.eat(EQ) {
                        self.expr()?;
                        self.finish(start, BIND);
                        return Ok(());
                    }
                    self.rewind(start, pos);
                }
                let place = self.expr()?;
                if self.kind() != COLON_EQ {
                    return Ok(());
                }
                if !place {
                    return Err(Error {
                        span: self.tokens[pos.i]
                            .span
                            .cover(self.tokens[self.pos.prev].span),
                        ..self.error(ErrorKind::InvalidPlace)
                    });
                }
                self.bump();
                self.expr()?;
                STORE
            }
        };
        self.finish(start, kind);
        Ok(())
    }

    fn pattern(&mut self) -> Result {
        self.nested(Self::pattern_inner)
    }

    fn pattern_inner(&mut self) -> Result {
        let start = self.mark();
        if self.kind() == L_PAREN {
            self.tuple(false, |p| p.pattern().map(|()| false))?;
        } else if self.eat(MINUS) {
            if self.kind() != INTEGER {
                return self.expected(INTEGER);
            }
            self.bump();
            self.finish(start, ATOM);
        } else if self.literal() || self.kind() == UNDERSCORE {
            self.atom();
        } else {
            if self.kind() != IDENT {
                return self.expected(Expected::Pattern);
            }
            self.path()?;
            if self.eat(L_PAREN) {
                self.list(R_PAREN, Self::pattern)?;
                self.finish(start, APPLY);
            }
        }
        Ok(())
    }

    fn expr(&mut self) -> Result<bool> {
        self.expression(false)
    }

    fn expression(&mut self, before_body: bool) -> Result<bool> {
        self.nested(|p| p.expression_inner(before_body))
    }

    fn expression_inner(&mut self, before_body: bool) -> Result<bool> {
        let start = self.mark();
        let pos = self.pos;
        let parameters = match self.kind() {
            L_PAREN => {
                if !matches!(self.next(), IDENT | R_PAREN) {
                    return self.binary(1, before_body);
                }
                self.bump();
                self.list(R_PAREN, Self::maybe_typed_name).is_ok()
            }
            _ if self.kind() == IDENT && self.next() == THIN_ARROW => {
                self.atom();
                true
            }
            _ => return self.binary(1, before_body),
        };

        if parameters && self.kind() == THIN_ARROW {
            self.finish(start, PARAMS);
            self.bump();
            self.expression(before_body)?;
            self.finish(start, LAMBDA);
            return Ok(false);
        }

        self.rewind(start, pos);
        self.binary(1, before_body)
    }

    fn operator(&self) -> Option<(SyntaxKind, u8)> {
        let mut op = self.kind();
        if matches!(op, LT | GT) && self.tokens[self.pos.i + 1].kind == op {
            op = if op == LT { LT_LT } else { GT_GT };
        }
        let prec = match op {
            DOT_DOT => 1,
            PIPE_PIPE => 2,
            AMP_AMP => 3,
            EQ_EQ | BANG_EQ | LT | GT | LT_EQ | GT_EQ => 4,
            AMP | PIPE | CARET | LT_LT | GT_GT => 5,
            PLUS | MINUS | PLUS_PERCENT | MINUS_PERCENT | PLUS_PIPE | MINUS_PIPE => 6,
            STAR | SLASH | PERCENT | STAR_PERCENT => 7,
            _ => return None,
        };
        Some((op, prec))
    }

    fn binary(&mut self, min: u8, before_body: bool) -> Result<bool> {
        let start = self.mark();
        let mut place = self.prefix()?;
        let mut previous = None;
        while let Some((op, prec)) = self.operator() {
            if prec < min {
                break;
            }
            let mut span = self.tokens[self.pos.i].span;
            if matches!(op, LT_LT | GT_GT) {
                self.trivia();
                self.pos.i += 1;
                span = span.cover(self.tokens[self.pos.i].span);
                self.consume(op, Event::Shift(op));
            } else {
                self.bump();
            }
            if let Some((prev, p, earlier)) = previous {
                if prec == p {
                    let kind = match p {
                        1 | 4 => Some(ErrorKind::NonAssociative { op }),
                        5 if prev != op => Some(ErrorKind::MixedBitwise {
                            first: prev,
                            second: op,
                        }),
                        _ => None,
                    };
                    if let Some(kind) = kind {
                        return Err(Error {
                            kind,
                            span,
                            related: Some(earlier),
                        });
                    }
                }
            }
            let open_range = op == DOT_DOT
                && (matches!(
                    self.kind(),
                    EOF | NEWLINE | SEMI | COMMA | R_PAREN | R_BRACK | R_BRACE
                ) || (before_body && self.kind() == L_BRACE));
            if !open_range {
                self.nested(|p| p.binary(prec + 1, before_body))?;
            }
            self.finish(start, BINARY);
            place = false;
            previous = Some((op, prec, span));
        }
        Ok(place)
    }

    fn prefix(&mut self) -> Result<bool> {
        let start = self.mark();
        if matches!(self.kind(), AMP | AMP_AMP) {
            self.borrow_operand(Self::prefix)?;
            self.finish(start, PREFIX);
            return Ok(false);
        }
        if matches!(self.kind(), STAR | MINUS | BANG) {
            let op = self.bump();
            let place = self.nested(Self::prefix)?;
            self.finish(start, PREFIX);
            return Ok(place && op == STAR);
        }
        let mut place = self.primary()?;
        loop {
            let kind = match self.kind() {
                DOT => {
                    self.bump();
                    self.field()?;
                    FIELD
                }
                QUESTION => {
                    self.bump();
                    TRY
                }
                L_BRACK => {
                    self.bump();
                    self.expr()?;
                    self.need(R_BRACK)?;
                    INDEX
                }
                L_PAREN => {
                    self.bump();
                    self.list(R_PAREN, |p| {
                        if p.kind() != IDENT || p.next() != COLON {
                            return p.expr().map(drop);
                        }
                        let arg = p.mark();
                        p.name_atom()?;
                        p.need(COLON)?;
                        p.expr()?;
                        p.finish(arg, CONSTRAINT);
                        Ok(())
                    })?;
                    CALL
                }
                COLON_COLON => {
                    self.bump();
                    self.angles(|p| p.ty().map(drop))?;
                    SPECIALIZE
                }
                _ => break,
            };
            place &= matches!(kind, FIELD | INDEX);
            self.finish(start, kind);
        }
        Ok(place)
    }

    fn array(&mut self) -> Result<SyntaxKind> {
        self.need(L_BRACK)?;
        if self.eat(R_BRACK) {
            return Ok(ARRAY);
        }
        self.expr()?;
        if self.eat(SEMI) {
            self.expr()?;
            self.need(R_BRACK)?;
            return Ok(REPEAT);
        }
        if self.eat(COMMA) {
            self.list(R_BRACK, |p| p.expr().map(drop))?;
            return Ok(ARRAY);
        }
        self.need(R_BRACK)?;
        Ok(ARRAY)
    }

    fn primary(&mut self) -> Result<bool> {
        let start = self.mark();
        let kind = match self.kind() {
            s if self.literal() || s == SELF_KW => {
                self.atom();
                return Ok(s == SELF_KW);
            }
            _ if self.kind() == IDENT => return self.path(),
            L_PAREN => return self.tuple(true, Self::expr),
            L_BRACK => self.array()?,
            L_BRACE => {
                self.block()?;
                return Ok(false);
            }
            IF_KW => {
                self.bump();
                self.expression(true)?;
                self.block()?;
                if self.eat(ELSE_KW) {
                    if self.kind() == IF_KW {
                        self.nested(Self::primary)?;
                    } else {
                        self.block()?;
                    }
                }
                IF
            }
            MATCH_KW => {
                self.match_expr()?;
                MATCH
            }
            FOR_KW => {
                self.bump();
                self.name_atom()?;
                self.need(IN_KW)?;
                self.expression(true)?;
                self.block()?;
                FOR
            }
            WHILE_KW => {
                self.bump();
                self.expression(true)?;
                self.block()?;
                WHILE
            }
            LOOP_KW | UNSAFE_KW => {
                let kind = if self.bump() == LOOP_KW { LOOP } else { UNSAFE };
                self.block()?;
                kind
            }
            _ => return self.expected(Expected::Expression),
        };
        self.finish(start, kind);
        Ok(false)
    }

    fn match_expr(&mut self) -> Result {
        self.bump();
        self.expression(true)?;
        self.need(L_BRACE)?;
        while !self.eat(R_BRACE) {
            if self.item_boundary() {
                return self.expected(R_BRACE);
            }
            let start = self.mark();
            let pos = self.pos;
            if let Err(e) = self.arm() {
                self.recover(start, pos, e, COMMA);
                continue;
            }
            if !self.eat(COMMA)
                && !self.eat(NEWLINE)
                && self.kind() != R_BRACE
                && !self.implicit_close(R_BRACE)
            {
                let start = self.mark();
                self.events
                    .push(Event::Error(self.error(ErrorKind::Unexpected {
                        expected: vec![Expected::Token(COMMA), Expected::Token(NEWLINE)],
                        found: self.kind(),
                    })));
                if self.eat(SEMI) {
                    self.finish(start, ERROR);
                }
            }
        }
        Ok(())
    }

    fn arm(&mut self) -> Result {
        let arm = self.mark();
        self.pattern()?;
        if self.kind() == IF_KW {
            let guard = self.mark();
            self.bump();
            self.nested(|p| p.binary(1, false))?;
            self.finish(guard, GUARD);
        }
        self.need(THIN_ARROW)?;
        self.expr()?;
        self.finish(arm, ARM);
        Ok(())
    }
}
