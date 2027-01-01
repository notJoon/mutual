use super::*;

impl Parser<'_> {
    pub(super) fn block(&mut self) -> Result {
        let block = self.mark();
        self.need(L_BRACE)?;
        while !self.eat(R_BRACE) {
            if self.kind() == EOF || (self.item_boundary() && !self.closed_later()) {
                return self.expected(R_BRACE);
            }
            if self.item_boundary() {
                self.nested_item();
                continue;
            }
            self.terminated(Self::stmt);
        }
        self.finish(block, BLOCK);
        Ok(())
    }

    // Distinguishes an item declared inside this block from an item that follows a block
    // missing its `}`: only the former leaves a closing brace for this block.
    fn closed_later(&self) -> bool {
        let mut depth = 0usize;
        for token in &self.tokens[self.pos.i..] {
            match token.kind {
                L_BRACE => depth += 1,
                R_BRACE if depth == 0 => return true,
                R_BRACE => depth -= 1,
                _ => {}
            }
        }
        false
    }

    fn nested_item(&mut self) {
        let checkpoint = self.checkpoint();
        let error = self.error(ErrorKind::ItemInFunction);
        if let Err(e) = self.nested(Self::item) {
            let error = if e.kind == ErrorKind::NestingLimit {
                e
            } else {
                error
            };
            return self.recover(checkpoint, error, SEMI);
        }
        self.events.push(Event::Error(error));
        self.finish(checkpoint.event, ERROR);
        if !self.eat(NEWLINE) {
            self.eat(SEMI);
        }
    }

    pub(super) fn stmt(&mut self) -> Result {
        // Reports `let` once and parses the binding that follows it.
        while self.kind() == IDENT
            && self.text() == "let"
            && matches!(self.next(), IDENT | MUT_KW | L_PAREN | L_BRACK | UNDERSCORE)
        {
            let error = self.error(ErrorKind::Unsupported(Construct::Let));
            self.events.push(Event::Error(error));
            let start = self.mark();
            self.bump();
            self.finish(start, ERROR);
        }
        let checkpoint = self.checkpoint();
        if self.eat(MUT_KW) {
            self.name_atom()?;
            let annotated = self.eat(COLON);
            if annotated {
                self.ty()?;
            }
            let kind = if annotated && self.kind() != EQ {
                MUT_DECL
            } else {
                self.need(EQ)?;
                self.expr()?;
                MUT_BIND
            };
            self.finish(checkpoint.event, kind);
            return Ok(());
        }
        let binding_candidate = match self.kind() {
            L_PAREN | L_BRACK => true,
            MINUS => self.next() == INTEGER,
            IDENT => matches!(self.next(), EQ | COLON | COLON_COLON | L_PAREN | L_BRACE),
            token => (token == UNDERSCORE || self.literal()) && matches!(self.next(), EQ | COLON),
        };
        if binding_candidate && self.pattern().is_ok() {
            // After `pattern :` only a type can follow, so its own error is the one to report.
            if self.eat(COLON) {
                self.ty()?;
            }
            if self.eat(EQ) {
                self.expr()?;
                self.finish(checkpoint.event, BIND);
                return Ok(());
            }
        }
        self.rewind(checkpoint);
        self.statement_body(checkpoint, false)
    }

    pub(super) fn statement_body(&mut self, checkpoint: Checkpoint, in_arm: bool) -> Result {
        let at_end = |p: &Self| {
            matches!(p.kind(), EOF | R_BRACE | NEWLINE | SEMI) || (in_arm && p.kind() == COMMA)
        };
        let kind = match self.kind() {
            RETURN_KW => {
                self.bump();
                if !at_end(self) {
                    self.expr()?;
                }
                RETURN
            }
            BREAK_KW => {
                self.bump();
                if !at_end(self) {
                    let error = self.unexpected(Expected::StatementEnd);
                    return Err(error.hint("`break` does not take a value"));
                }
                BREAK
            }
            CONTINUE_KW => {
                self.bump();
                CONTINUE
            }
            _ => {
                let place = self.expr()?;
                if !in_arm && self.kind() == COLON {
                    // Consuming the type keeps a `;` in `[T; n]` from ending the statement.
                    let error = self.unexpected(Expected::StatementEnd);
                    self.bump();
                    let _ = self.ty();
                    return Err(error.hint("annotate a binding as in `x: i32 = 1`"));
                }
                let compound = self.compound();
                if self.kind() != COLON_EQ && compound.is_none() {
                    return Ok(());
                }
                if !place {
                    return Err(Error {
                        span: self.tokens[checkpoint.cursor.i]
                            .span
                            .cover(self.tokens[self.pos.prev].span),
                        ..self.error(ErrorKind::InvalidPlace {
                            op: compound.unwrap_or(COLON_EQ),
                        })
                    });
                }
                if let Some(op) = compound {
                    self.glue(op);
                } else {
                    self.bump();
                }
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
                    if p.eat(DOT_DOT) {
                        p.finish(field, REST);
                        return p.record_end(
                            "`..` must end the pattern, with no base or trailing comma",
                        );
                    }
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
