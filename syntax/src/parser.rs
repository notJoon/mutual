use crate::event::{build, Event};
use crate::lexer::{natural, Token};
use crate::{Error, ErrorKind, Parse, Span, SyntaxKind};
use SyntaxKind::*;

type Result<T = ()> = std::result::Result<T, Error>;

#[derive(Clone, Copy, Default)]
struct Cursor {
    i: usize,
    raw: usize,
    prev: usize,
    open: Option<usize>,
    newline: Option<Span>,
    asi: bool,
}

struct Parser<'a> {
    tokens: Vec<Token<'a>>,
    // Each opener links to its enclosing opener, including across speculative parses.
    parents: Vec<Option<usize>>,
    pos: Cursor,
    events: Vec<Event>,
}

fn item_start(s: &str) -> bool {
    matches!(
        s,
        "fn" | "struct" | "enum" | "impl" | "trait" | "import" | "pub" | "copy" | "linear" | "view"
    )
}

pub(crate) fn parse(tokens: Vec<Token<'_>>, errors: Vec<Error>) -> Parse {
    let mut p = Parser {
        parents: vec![None; tokens.len()],
        tokens,
        pos: Cursor::default(),
        events: Vec::new(),
    };
    p.skip_trivia();
    while p.peek() != "" {
        let start = p.mark();
        let pos = p.pos;
        let result = if item_start(p.peek()) {
            p.item().and_then(|()| p.end())
        } else {
            Err(p.error(ErrorKind::TopLevelStatement))
        };
        if let Err(e) = result {
            p.recover(start, pos, e, ";");
        }
    }
    p.trivia();
    p.finish(0, FILE);
    build(p.events, &p.tokens, errors)
}

impl<'a> Parser<'a> {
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
        while self.tokens[self.pos.i].kind.trivia() {
            let t = &self.tokens[self.pos.i];
            if t.kind == NEWLINE {
                self.pos.newline.get_or_insert(t.span);
            }
            self.pos.i += 1;
        }
        if self
            .pos
            .open
            .is_some_and(|i| matches!(self.tokens[i].text, "(" | "["))
        {
            self.pos.newline = None;
        }
    }

    fn peek(&self) -> &'a str {
        match self.kind() {
            NEWLINE => "\n",
            ERROR => "<invalid>",
            _ => self.tokens[self.pos.i].text,
        }
    }

    fn kind(&self) -> SyntaxKind {
        if self.pos.asi {
            return NEWLINE;
        }
        self.tokens[self.pos.i].kind
    }

    fn literal(&self) -> bool {
        matches!(self.kind(), INTEGER | STRING) || matches!(self.peek(), "true" | "false")
    }

    fn item_boundary(&self) -> bool {
        if self.peek() == "fn" {
            return self.next_token().kind == IDENT;
        }
        item_start(self.peek())
            && (self.pos.open.is_none()
                || self.tokens[..self.pos.i]
                    .iter()
                    .rev()
                    .take_while(|t| t.kind.trivia())
                    .any(|t| t.kind == NEWLINE))
    }

    fn next_token(&self) -> &Token<'a> {
        self.tokens[self.pos.i + 1..]
            .iter()
            .find(|t| !t.kind.trivia())
            .unwrap_or(self.tokens.last().unwrap())
    }

    fn next(&self) -> &'a str {
        self.next_token().text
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

    fn expected<T>(&self, expected: &'static str) -> Result<T> {
        let found = self.peek();
        if found.is_empty()
            || self.item_boundary()
            || (matches!(found, ")" | "]" | "}") && matches!(expected, ")" | "]" | "}"))
        {
            if let Some(i) = self.pos.open {
                return Err(self.unclosed(i));
            }
        }
        Err(self.unexpected(expected))
    }

    fn unexpected(&self, expected: &'static str) -> Error {
        self.error(ErrorKind::Unexpected {
            expected: vec![expected],
            found: self.peek().into(),
        })
    }

    fn bump(&mut self) -> &'a str {
        let s = self.peek();
        if self.pos.asi {
            self.pos.asi = false;
            return s;
        }
        if s.is_empty() {
            return s;
        }
        self.trivia();
        self.events.push(Event::Token);
        match s {
            "(" | "[" | "{" => {
                self.parents[self.pos.i] = self.pos.open;
                self.pos.open = Some(self.pos.i);
            }
            ")" | "]" | "}" => self.pos.open = self.pos.open.and_then(|i| self.parents[i]),
            _ => {}
        }
        self.pos.prev = self.pos.i;
        self.pos.i += 1;
        self.pos.raw = self.pos.i;
        self.skip_trivia();
        self.pos.asi = self.pos.newline.is_some()
            && (matches!(
                self.tokens[self.pos.prev].kind,
                IDENT | INTEGER | STRING | ERROR
            ) || matches!(
                s,
                "true"
                    | "false"
                    | ")"
                    | "]"
                    | "}"
                    | "?"
                    | "self"
                    | "return"
                    | "break"
                    | "continue"
                    | "_"
                    | ".."
            ));
        s
    }

    fn recover(&mut self, start: usize, pos: Cursor, error: Error, separator: &str) {
        if self.tokens[self.pos.i].kind != ERROR || error.span != self.tokens[self.pos.i].span {
            self.events.push(Event::Error(error));
        }
        while !self.peek().is_empty() {
            let token = self.peek();
            if matches!(token, ";" | "}") {
                let inner_block = std::iter::successors(self.pos.open, |&i| self.parents[i])
                    .take_while(|&i| i >= pos.i)
                    .find(|&i| self.tokens[i].text == "{");
                if inner_block.is_none() {
                    // Keep the caller's closing brace, but consume stray file-level braces.
                    if token == ";" || (self.pos.i == pos.i && pos.open.is_none()) {
                        self.bump();
                    }
                    break;
                }
                if token == "}" {
                    self.pos.open = inner_block;
                }
            } else if self.pos.open == pos.open && (token == separator || token == "\n") {
                self.bump();
                break;
            }
            if self.pos.i != pos.i && self.item_boundary() {
                break;
            }
            self.bump();
        }
        if self.peek().is_empty() {
            while let Some(i) = self.pos.open.filter(|&i| i >= pos.i) {
                self.events.push(Event::Error(self.unclosed(i)));
                self.pos.open = self.parents[i];
            }
        }
        self.pos.open = pos.open;
        self.finish(start, ERROR);
    }

    fn implicit_close(&self, end: &str) -> bool {
        self.peek().is_empty()
            && self.pos.open.is_some_and(|i| {
                matches!(
                    (self.tokens[i].text, end),
                    ("(", ")") | ("[", "]") | ("{", "}")
                )
            })
    }

    fn eat(&mut self, s: &str) -> bool {
        if self.peek() == s {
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

    fn need(&mut self, s: &'static str) -> Result {
        if self.eat(s) {
            return Ok(());
        }
        self.expected(s)
    }

    fn end(&mut self) -> Result {
        if self.eat("\n") || self.eat(";") || matches!(self.peek(), "}" | "") {
            return Ok(());
        }
        self.expected("statement end")
    }

    fn ident(&mut self) -> Result {
        if self.kind() != IDENT {
            return self.expected("name");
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
        while self.peek() == "::" && self.next() != "<" {
            self.bump();
            self.ident()?;
            single = false;
        }
        self.finish(start, ATOM);
        Ok(single)
    }

    fn field(&mut self) -> Result {
        if !natural(self.peek()) {
            return self.name_atom();
        }
        self.atom();
        Ok(())
    }

    fn list(&mut self, end: &'static str, mut element: impl FnMut(&mut Self) -> Result) -> Result {
        while self.peek() != end && !self.implicit_close(end) {
            element(self)?;
            if !self.eat(",") {
                break;
            }
        }
        if end == "}" {
            self.eat("\n");
        }
        self.need(end)?;
        if end == ">" {
            self.pos.asi = self.pos.newline.is_some();
        }
        Ok(())
    }

    fn angles(&mut self, element: impl FnMut(&mut Self) -> Result) -> Result {
        self.need("<")?;
        if self.peek() == ">" {
            return self.expected("angle argument");
        }
        self.list(">", element)
    }

    // Grouping preserves the inner expression's place or function-type property.
    fn tuple(
        &mut self,
        annotation: bool,
        element: impl Fn(&mut Self) -> Result<bool>,
    ) -> Result<bool> {
        let start = self.mark();
        self.need("(")?;
        if self.eat(")") {
            self.finish(start, UNIT);
            return Ok(false);
        }
        let first = element(self)?;
        if annotation && self.eat(":") {
            self.ty()?;
            self.need(")")?;
            self.finish(start, ANNOTATION);
            return Ok(false);
        }
        if self.eat(",") {
            self.list(")", |p| element(p).map(drop))?;
            self.finish(start, TUPLE);
            return Ok(false);
        }
        self.need(")")?;
        self.finish(start, GROUP);
        Ok(first)
    }

    fn item(&mut self) -> Result {
        let start = self.mark();
        let public = self.eat("pub");
        self.item_body()?;
        if public {
            self.finish(start, PUB_ITEM);
        }
        Ok(())
    }

    fn item_body(&mut self) -> Result {
        let start = self.mark();
        let kind = match self.peek() {
            "import" => {
                self.bump();
                self.path()?;
                IMPORT
            }
            "fn" => return self.function(),
            "impl" => {
                self.bump();
                self.ty()?;
                let target = self.mark();
                if self.eat("for") {
                    self.ty()?;
                    self.finish(target, FOR_TYPE);
                }
                self.methods()?;
                IMPL
            }
            "trait" => {
                self.bump();
                self.header()?;
                self.methods()?;
                TRAIT
            }
            _ => {
                if matches!(self.peek(), "copy" | "linear") {
                    self.atom();
                }
                if self.peek() == "view" {
                    self.atom();
                }
                let kind = match self.peek() {
                    "struct" => STRUCT,
                    "enum" => ENUM,
                    _ => return self.expected("item"),
                };
                self.bump();
                self.header()?;
                self.need("{")?;
                self.list("}", |p| {
                    if kind == STRUCT {
                        return p.constraint();
                    }
                    let variant = p.mark();
                    p.name_atom()?;
                    if p.eat("(") {
                        p.list(")", |p| p.ty().map(drop))?;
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
        self.need("{")?;
        while !self.eat("}") {
            if self.peek().is_empty()
                || (item_start(self.peek()) && !matches!(self.peek(), "fn" | "pub"))
            {
                return self.expected("}");
            }
            let start = self.mark();
            let pos = self.pos;
            let public = self.eat("pub");
            let result = self.function().and_then(|()| {
                if public {
                    self.finish(start, PUB_ITEM);
                }
                self.end()
            });
            if let Err(e) = result {
                self.recover(start, pos, e, ";");
            }
        }
        Ok(())
    }

    fn header(&mut self) -> Result {
        self.name_atom()?;
        if self.peek() == "<" {
            let start = self.mark();
            self.angles(Self::maybe_typed_name)?;
            self.finish(start, GENERICS);
        }
        Ok(())
    }

    fn maybe_typed_name(&mut self) -> Result {
        let start = self.mark();
        self.name_atom()?;
        if self.eat(":") {
            self.ty()?;
            self.finish(start, CONSTRAINT);
        }
        Ok(())
    }

    fn constraint(&mut self) -> Result {
        let start = self.mark();
        self.name_atom()?;
        self.need(":")?;
        self.ty()?;
        self.finish(start, CONSTRAINT);
        Ok(())
    }

    fn function(&mut self) -> Result {
        let start = self.mark();
        self.need("fn")?;
        self.header()?;
        let params = self.mark();
        self.need("(")?;
        self.list(")", |p| {
            let group = p.mark();
            if p.eat("&") {
                p.eat("mut");
                if p.peek() != "self" {
                    return p.expected("self");
                }
                p.atom();
                p.finish(group, PREFIX);
            } else if p.peek() == "self" {
                p.atom();
            } else {
                p.name_atom()?;
                while p.eat(",") {
                    p.name_atom()?;
                }
                p.need(":")?;
                p.ty()?;
                p.finish(group, PARAM_GROUP);
            }
            Ok(())
        })?;
        self.finish(params, PARAMS);
        if self.peek() == "->" {
            let ret = self.mark();
            self.bump();
            self.ty()?;
            self.finish(ret, RET);
        }
        if self.peek() == "from" {
            let from = self.mark();
            self.bump();
            self.source()?;
            while self.eat(",") {
                self.source()?;
            }
            self.finish(from, FROM);
        }
        if self.peek() == "use" {
            let uses = self.mark();
            self.bump();
            self.need("(")?;
            loop {
                let slot = self.mark();
                self.slot_name()?;
                self.need(":")?;
                loop {
                    let access = self.mark();
                    let mutable = self.eat("mut");
                    self.source()?;
                    if mutable {
                        self.finish(access, MODE);
                    }
                    if self.peek() == ")" || self.implicit_close(")") {
                        break;
                    }
                    self.need(",")?;
                    if self.next() == ":" {
                        break;
                    }
                }
                self.finish(slot, SLOT);
                if self.eat(")") {
                    break;
                }
            }
            self.finish(uses, USE);
        }
        if self.peek() == "where" {
            let clause = self.mark();
            self.bump();
            self.constraint()?;
            while self.eat(",") {
                self.constraint()?;
            }
            self.finish(clause, WHERE);
        }
        if self.peek() == "{" {
            self.block()?;
        }
        self.finish(start, FN_DEF);
        Ok(())
    }

    fn slot_name(&mut self) -> Result {
        if self.peek() == "self" {
            self.atom();
            return Ok(());
        }
        self.name_atom()
    }

    fn source(&mut self) -> Result {
        let start = self.mark();
        self.slot_name()?;
        while self.eat(".") {
            self.field()?;
            self.finish(start, FIELD);
        }
        Ok(())
    }

    fn ty(&mut self) -> Result<bool> {
        let start = self.mark();
        if self.eat("forall") {
            self.name_atom()?;
            while !self.eat(".") {
                self.name_atom()?;
            }
            self.ty()?;
            self.finish(start, FORALL);
            return Ok(false);
        }
        let mode = matches!(self.peek(), "mut" | "once");
        if mode {
            self.bump();
        }
        let arrow = self.mark();
        let function = self.base_ty()?;
        if self.eat("->") {
            self.ty()?;
            self.finish(arrow, ARROW);
            if mode {
                self.finish(start, MODE);
            }
            return Ok(true);
        }
        if mode {
            return self.expected("function arrow");
        }
        Ok(function)
    }

    fn borrow(&mut self) {
        if !self.eat("mut") {
            self.eat("out");
        }
    }

    fn base_ty(&mut self) -> Result<bool> {
        let start = self.mark();
        let kind = match self.peek() {
            "&" => {
                self.bump();
                self.borrow();
                self.base_ty()?;
                PREFIX
            }
            "(" => return self.tuple(false, Self::ty),
            "[" => {
                self.bump();
                self.ty()?;
                if self.eat(";") {
                    if !natural(self.peek()) {
                        return self.expected("array length");
                    }
                    self.atom();
                }
                self.need("]")?;
                ARRAY_TYPE
            }
            "dyn" | "fn" => {
                let kind = if self.bump() == "fn" {
                    FN_TYPE
                } else {
                    DYN_TYPE
                };
                self.need("(")?;
                if !self.ty()? {
                    return self.expected("function type");
                }
                self.need(")")?;
                kind
            }
            _ => {
                self.path()?;
                if self.peek() != "<" {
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
        self.need("{")?;
        while !self.eat("}") {
            if self.peek().is_empty() || self.item_boundary() {
                return self.expected("}");
            }
            let start = self.mark();
            let pos = self.pos;
            if let Err(e) = self.stmt().and_then(|()| self.end()) {
                self.recover(start, pos, e, ";");
            }
        }
        self.finish(block, BLOCK);
        Ok(())
    }

    fn stmt(&mut self) -> Result {
        let start = self.mark();
        let kind = match self.peek() {
            "return" => {
                self.bump();
                if !matches!(self.peek(), "" | "}" | "\n" | ";") {
                    self.expr()?;
                }
                RETURN
            }
            "break" => {
                self.bump();
                BREAK
            }
            "continue" => {
                self.bump();
                CONTINUE
            }
            "mut" => {
                self.bump();
                self.name_atom()?;
                if self.eat(":") {
                    self.ty()?;
                    MUT_DECL
                } else {
                    self.need("=")?;
                    self.expr()?;
                    MUT_BIND
                }
            }
            _ => {
                let pos = self.pos;
                let binding_candidate = match self.peek() {
                    "(" => true,
                    "-" => self.next_token().kind == INTEGER,
                    _ if self.kind() == IDENT => matches!(self.next(), "=" | "::" | "("),
                    token => (token == "_" || self.literal()) && self.next() == "=",
                };
                if binding_candidate {
                    if self.pattern().is_ok() && self.eat("=") {
                        self.expr()?;
                        self.finish(start, BIND);
                        return Ok(());
                    }
                    self.rewind(start, pos);
                }
                let place = self.expr()?;
                if self.peek() != ":=" {
                    return Ok(());
                }
                if !place {
                    return Err(Error {
                        span: Span {
                            start: self.tokens[pos.i].span.start,
                            end: self.tokens[self.pos.prev].span.end,
                        },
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
        let start = self.mark();
        if self.peek() == "(" {
            self.tuple(false, |p| p.pattern().map(|()| false))?;
        } else if self.eat("-") {
            if self.kind() != INTEGER {
                return self.expected("integer");
            }
            self.bump();
            self.finish(start, ATOM);
        } else if self.literal() || self.peek() == "_" {
            self.atom();
        } else {
            self.path()?;
            if self.eat("(") {
                self.list(")", Self::pattern)?;
                self.finish(start, APPLY);
            }
        }
        Ok(())
    }

    fn expr(&mut self) -> Result<bool> {
        self.expression(false)
    }

    fn expression(&mut self, before_body: bool) -> Result<bool> {
        let start = self.mark();
        let pos = self.pos;
        let parameters = match self.peek() {
            "(" => {
                let next = self.next_token();
                if next.kind != IDENT && next.text != ")" {
                    return self.binary(1, before_body);
                }
                self.bump();
                self.list(")", Self::maybe_typed_name).is_ok()
            }
            _ if self.kind() == IDENT && self.next() == "->" => {
                self.atom();
                true
            }
            _ => return self.binary(1, before_body),
        };

        if parameters && self.peek() == "->" {
            self.finish(start, PARAMS);
            self.bump();
            self.expression(before_body)?;
            self.finish(start, LAMBDA);
            return Ok(false);
        }

        self.rewind(start, pos);
        self.binary(1, before_body)
    }

    fn operator(&self) -> Option<(&'a str, u8)> {
        let mut op = self.peek();
        if matches!(op, "<" | ">") && self.tokens[self.pos.i + 1].text == op {
            op = if op == "<" { "<<" } else { ">>" };
        }
        let prec = match op {
            ".." => 1,
            "||" => 2,
            "&&" => 3,
            "==" | "!=" | "<" | ">" | "<=" | ">=" => 4,
            "&" | "|" | "^" | "<<" | ">>" => 5,
            "+" | "-" | "+%" | "-%" | "+|" | "-|" => 6,
            "*" | "/" | "%" | "*%" => 7,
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
            self.bump();
            if matches!(op, "<<" | ">>") {
                span.end = self.tokens[self.pos.i].span.end;
                self.bump();
            }
            if let Some((prev, p, earlier)) = previous {
                if prec == p {
                    let kind = match p {
                        1 | 4 => Some(ErrorKind::NonAssociative { op: op.into() }),
                        5 if prev != op => Some(ErrorKind::MixedBitwise {
                            first: String::from(prev),
                            second: op.into(),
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
            let open_range = op == ".."
                && (matches!(self.peek(), "" | "\n" | ";" | "," | ")" | "]" | "}")
                    || (before_body && self.peek() == "{"));
            if !open_range {
                self.binary(prec + 1, before_body)?;
            }
            self.finish(start, BINARY);
            place = false;
            previous = Some((op, prec, span));
        }
        Ok(place)
    }

    fn prefix(&mut self) -> Result<bool> {
        let start = self.mark();
        if matches!(self.peek(), "&&" | "&" | "*" | "-" | "!") {
            let op = self.bump();
            if matches!(op, "&" | "&&") {
                self.borrow();
            }
            let place = self.prefix()?;
            self.finish(start, PREFIX);
            return Ok(place && op == "*");
        }
        let mut place = self.primary()?;
        loop {
            let kind = match self.peek() {
                "." => {
                    self.bump();
                    self.field()?;
                    FIELD
                }
                "?" => {
                    self.bump();
                    TRY
                }
                "[" => {
                    self.bump();
                    self.expr()?;
                    self.need("]")?;
                    INDEX
                }
                "(" => {
                    self.bump();
                    self.list(")", |p| {
                        if p.kind() != IDENT || p.next() != ":" {
                            return p.expr().map(drop);
                        }
                        let arg = p.mark();
                        p.name_atom()?;
                        p.need(":")?;
                        p.expr()?;
                        p.finish(arg, CONSTRAINT);
                        Ok(())
                    })?;
                    CALL
                }
                "::" => {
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
        self.need("[")?;
        if self.eat("]") {
            return Ok(ARRAY);
        }
        self.expr()?;
        if self.eat(";") {
            self.expr()?;
            self.need("]")?;
            return Ok(REPEAT);
        }
        if self.eat(",") {
            self.list("]", |p| p.expr().map(drop))?;
            return Ok(ARRAY);
        }
        self.need("]")?;
        Ok(ARRAY)
    }

    fn primary(&mut self) -> Result<bool> {
        let start = self.mark();
        let kind = match self.peek() {
            s if self.literal() || s == "self" => {
                self.atom();
                return Ok(s == "self");
            }
            _ if self.kind() == IDENT => return self.path(),
            "(" => return self.tuple(true, Self::expr),
            "[" => self.array()?,
            "{" => {
                self.block()?;
                return Ok(false);
            }
            "if" => {
                self.bump();
                self.expression(true)?;
                self.block()?;
                if self.eat("else") {
                    if self.peek() == "if" {
                        self.primary()?;
                    } else {
                        self.block()?;
                    }
                }
                IF
            }
            "match" => {
                self.match_expr()?;
                MATCH
            }
            "for" => {
                self.bump();
                self.name_atom()?;
                self.need("in")?;
                self.expression(true)?;
                self.block()?;
                FOR
            }
            "while" => {
                self.bump();
                self.expression(true)?;
                self.block()?;
                WHILE
            }
            "loop" | "unsafe" => {
                let kind = if self.bump() == "loop" { LOOP } else { UNSAFE };
                self.block()?;
                kind
            }
            _ => return self.expected("expression"),
        };
        self.finish(start, kind);
        Ok(false)
    }

    fn match_expr(&mut self) -> Result {
        self.bump();
        self.expression(true)?;
        self.need("{")?;
        while !self.eat("}") {
            if self.item_boundary() {
                return self.expected("}");
            }
            let start = self.mark();
            let pos = self.pos;
            if let Err(e) = self.arm() {
                self.recover(start, pos, e, ",");
                continue;
            }
            if !self.eat(",") && !self.eat("\n") && self.peek() != "}" && !self.implicit_close("}")
            {
                let start = self.mark();
                self.events
                    .push(Event::Error(self.unexpected("comma or line end")));
                if self.eat(";") {
                    self.finish(start, ERROR);
                }
            }
        }
        Ok(())
    }

    fn arm(&mut self) -> Result {
        let arm = self.mark();
        self.pattern()?;
        if self.peek() == "if" {
            let guard = self.mark();
            self.bump();
            self.binary(1, false)?;
            self.finish(guard, GUARD);
        }
        self.need("->")?;
        self.expr()?;
        self.finish(arm, ARM);
        Ok(())
    }
}
