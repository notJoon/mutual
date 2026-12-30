use super::*;

impl Parser<'_> {
    pub(super) fn block(&mut self) -> Result {
        let block = self.mark();
        self.need(L_BRACE)?;
        while !self.eat(R_BRACE) {
            if self.kind() == EOF || self.item_boundary() {
                return self.expected(R_BRACE);
            }
            self.terminated(Self::stmt);
        }
        self.finish(block, BLOCK);
        Ok(())
    }

    pub(super) fn stmt(&mut self) -> Result {
        let checkpoint = self.checkpoint();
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
                let binding_candidate = match self.kind() {
                    L_PAREN | L_BRACK => true,
                    MINUS => self.next() == INTEGER,
                    IDENT => matches!(self.next(), EQ | COLON_COLON | L_PAREN | L_BRACE),
                    token => (token == UNDERSCORE || self.literal()) && self.next() == EQ,
                };
                if binding_candidate {
                    if self.pattern().is_ok() && self.eat(EQ) {
                        self.expr()?;
                        self.finish(checkpoint.event, BIND);
                        return Ok(());
                    }
                    self.rewind(checkpoint);
                }
                let place = self.expr()?;
                if self.kind() != COLON_EQ {
                    return Ok(());
                }
                if !place {
                    return Err(Error {
                        span: self.tokens[checkpoint.cursor.i]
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
        self.finish(checkpoint.event, kind);
        Ok(())
    }

    pub(super) fn pattern(&mut self) -> Result {
        self.nested(Self::pattern_inner)
    }

    fn pattern_inner(&mut self) -> Result {
        let start = self.mark();
        if self.kind() == L_PAREN {
            self.tuple(false, |p| p.pattern().map(|()| false))?;
        } else if self.eat(L_BRACK) {
            self.list(R_BRACK, Self::pattern)?;
            self.finish(start, ARRAY);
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
            } else if self.eat(L_BRACE) {
                self.list(R_BRACE, |p| {
                    let field = p.mark();
                    p.name_atom()?;
                    if p.eat(COLON) {
                        p.pattern()?;
                    }
                    p.finish(field, CONSTRAINT);
                    Ok(())
                })?;
                self.finish(start, RECORD);
            }
        }
        Ok(())
    }
}
