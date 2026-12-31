use super::*;

impl Parser<'_> {
    pub(super) fn item(&mut self) -> Result {
        if !item_start(self.kind()) {
            return Err(self.not_item(self.error(ErrorKind::TopLevelStatement)));
        }
        let start = self.mark();
        let public = self.eat(PUB_KW);
        self.item_body()?;
        if public {
            self.finish(start, PUB_ITEM);
        }
        Ok(())
    }

    // Explains a token that cannot start an item, or returns `fallback`.
    fn not_item(&self, fallback: Error) -> Error {
        let kind = match self.kind() {
            R_BRACE | R_PAREN | R_BRACK => ErrorKind::UnmatchedDelimiter {
                close: self.text().chars().next().unwrap(),
            },
            USE_KW => ErrorKind::Unsupported(Construct::Use),
            IDENT if self.text() == "const" && self.next() == IDENT => {
                ErrorKind::Unsupported(Construct::Const)
            }
            L_BRACE if fallback.kind == ErrorKind::TopLevelStatement => {
                return fallback.hint("move `{` onto the `fn` line");
            }
            _ => return fallback,
        };
        self.error(kind)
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
                    if p.kind() == PUB_KW {
                        return Err(p.unexpected(IDENT).hint("fields take no `pub`"));
                    }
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
            let checkpoint = self.checkpoint();
            let public = self.eat(PUB_KW);
            let result = self.function().and_then(|()| {
                if public {
                    self.finish(checkpoint.event, PUB_ITEM);
                }
                self.end()
            });
            if let Err(e) = result {
                self.recover(checkpoint, e, SEMI);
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

    pub(super) fn maybe_typed_name(&mut self) -> Result {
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
        self.need(FN_KW).map_err(|e| self.not_item(e))?;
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
                if p.kind() == MUT_KW {
                    let error = p.unexpected(IDENT);
                    return Err(error.hint("rebind the parameter in the body, as in `mut x = x`"));
                }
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
        if matches!(self.kind(), IDENT | COLON | AMP | L_PAREN | L_BRACK) {
            let error = self.unexpected(THIN_ARROW);
            return Err(error.hint("write `->` before the return type"));
        }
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
}
