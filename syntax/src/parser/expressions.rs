use super::*;

impl Parser<'_> {
    pub(super) fn expr(&mut self) -> Result<bool> {
        self.expression(false)
    }

    fn expression(&mut self, before_body: bool) -> Result<bool> {
        self.nested(|p| p.expression_inner(before_body))
    }

    fn expression_inner(&mut self, before_body: bool) -> Result<bool> {
        let checkpoint = self.checkpoint();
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
            self.finish(checkpoint.event, PARAMS);
            self.bump();
            self.expression(before_body)?;
            self.finish(checkpoint.event, LAMBDA);
            return Ok(false);
        }

        self.rewind(checkpoint);
        self.binary(1, before_body)
    }

    fn operator(&self) -> Option<(SyntaxKind, u8)> {
        let mut op = self.kind();
        if matches!(op, LT | GT | AMP) && self.tokens[self.pos.i + 1].kind == op {
            op = match op {
                LT => LT_LT,
                GT => GT_GT,
                _ => AMP_AMP,
            };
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
        let missing_start = min == 1 && self.kind() == DOT_DOT;
        let mut place = !missing_start && self.prefix(before_body)?;
        let mut previous = None;
        while let Some((op, prec)) = self.operator() {
            if prec < min {
                break;
            }
            self.reject_assignment_operator(op)?;
            let mut span = self.tokens[self.pos.i].span;
            if matches!(op, LT_LT | GT_GT | AMP_AMP) {
                self.trivia();
                self.pos.i += 1;
                span = span.cover(self.tokens[self.pos.i].span);
                self.consume(op, Event::Glue(op));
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
                        let mut error = Error {
                            related: Some(earlier),
                            ..Error::new(kind, span)
                        };
                        if (prev, op) == (LT, GT) {
                            error = error.hint("write type arguments as `f::<T>(x)`");
                        }
                        return Err(error);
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
            self.finish(
                start,
                if missing_start && op == DOT_DOT {
                    PREFIX
                } else {
                    BINARY
                },
            );
            place = false;
            previous = Some((op, prec, span));
        }
        Ok(place)
    }

    // Rejects `+=` and `++`, which would otherwise surface as a missing operand.
    fn reject_assignment_operator(&self, op: SyntaxKind) -> Result {
        let width = if matches!(op, LT_LT | GT_GT | AMP_AMP) {
            2
        } else {
            1
        };
        let next = &self.tokens[self.pos.i + width];
        let arithmetic = matches!(
            op,
            PLUS | MINUS | STAR | SLASH | PERCENT | AMP | PIPE | CARET | LT_LT | GT_GT
        );
        let construct = match (op, next.kind) {
            (PLUS, PLUS) => Construct::Increment,
            (_, EQ) if arithmetic => Construct::CompoundAssignment,
            _ => return Ok(()),
        };
        let span = self.tokens[self.pos.i].span.cover(next.span);
        Err(Error::new(ErrorKind::Unsupported(construct), span))
    }

    fn prefix(&mut self, before_body: bool) -> Result<bool> {
        let start = self.mark();
        if self.eat(AMP) {
            self.borrow();
            self.nested(|p| p.prefix(before_body))?;
            self.finish(start, PREFIX);
            return Ok(false);
        }
        if matches!(self.kind(), STAR | MINUS | BANG) {
            let op = self.bump();
            let place = self.nested(|p| p.prefix(before_body))?;
            self.finish(start, PREFIX);
            return Ok(place && op == STAR);
        }
        let mut place = self.primary(before_body)?;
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
                    self.list(R_PAREN, |p| p.expr().map(drop))?;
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

    // `..base` closes a struct literal and `..` a record pattern, so not even a trailing comma
    // may follow them.
    pub(super) fn record_end(&mut self, hint: &'static str) -> Result {
        self.eat(NEWLINE);
        if self.kind() == R_BRACE || self.implicit_close(R_BRACE) {
            return Ok(());
        }
        self.expected(R_BRACE).map_err(|e| e.with_hint(Some(hint)))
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
        self.separator(R_BRACK)?;
        self.need(R_BRACK)?;
        Ok(ARRAY)
    }

    fn primary(&mut self, before_body: bool) -> Result<bool> {
        let start = self.mark();
        let kind = match self.kind() {
            s if self.literal() || s == SELF_KW => {
                self.atom();
                return Ok(s == SELF_KW);
            }
            _ if self.kind() == IDENT => {
                let place = self.path()?;
                if before_body || !self.eat(L_BRACE) {
                    return Ok(place);
                }
                self.list(R_BRACE, |p| {
                    let field = p.mark();
                    if p.eat(DOT_DOT) {
                        let hint =
                            (p.kind() == R_BRACE).then_some("write the base, as in `..base`");
                        p.expr().map_err(|e| e.with_hint(hint))?;
                        p.finish(field, BASE);
                        return p.record_end(
                            "`..base` must be the last element, with no trailing comma",
                        );
                    }
                    p.name_atom()?;
                    if p.eat(COLON) {
                        p.expr()?;
                    }
                    p.finish(field, CONSTRAINT);
                    Ok(())
                })?;
                RECORD
            }
            L_PAREN => return self.tuple(true, Self::expr),
            L_BRACK => self.array()?,
            L_BRACE => {
                self.block()?;
                return Ok(false);
            }
            IF_KW => {
                self.condition()?;
                self.block()?;
                if self.eat(ELSE_KW) {
                    if self.kind() == IF_KW {
                        self.nested(|p| p.primary(before_body))?;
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
                self.pattern()?;
                self.need(IN_KW)?;
                self.expression(true)?;
                self.block()?;
                FOR
            }
            WHILE_KW => {
                self.condition()?;
                self.block()?;
                WHILE
            }
            LOOP_KW | UNSAFE_KW => {
                let kind = if self.bump() == LOOP_KW { LOOP } else { UNSAFE };
                self.block()?;
                kind
            }
            found => {
                let hint = match found {
                    PIPE | PIPE_PIPE => Some("lambdas are written `x -> e`"),
                    ELSE_KW => Some("put `else` on the same line as `}`"),
                    _ => None,
                };
                return self
                    .expected(Expected::Expression)
                    .map_err(|e| e.with_hint(hint));
            }
        };
        self.finish(start, kind);
        Ok(false)
    }

    fn condition(&mut self) -> Result {
        let keyword = self.bump();
        if self.kind() != IDENT || self.text() != "let" {
            return self.expression(true).map(drop);
        }
        let speculative = match self.next() {
            IDENT | UNDERSCORE | INTEGER | STRING | TRUE_KW | FALSE_KW | MUT_KW => false,
            L_PAREN | L_BRACK | MINUS => true,
            _ => return self.expression(true).map(drop),
        };
        let checkpoint = self.checkpoint();
        self.bump();
        self.eat(NEWLINE);
        if self.kind() == MUT_KW {
            return Err(self
                .unexpected(Expected::Pattern)
                .hint("patterns cannot use `mut`"));
        }
        let pattern = self.pattern();
        if speculative && (pattern.is_err() || self.kind() != EQ) {
            self.rewind(checkpoint);
            return self.expression(true).map(drop);
        }
        pattern?;
        if self.kind() == EQ_EQ {
            let hint = if keyword == IF_KW {
                "`if let` tests a pattern with `=`"
            } else {
                "`while let` tests a pattern with `=`"
            };
            return Err(self.unexpected(EQ).hint(hint));
        }
        self.need(EQ)?;
        self.nested(|p| p.binary(4, true))?;
        if matches!(self.operator(), Some((AMP_AMP | PIPE_PIPE, _))) {
            let hint = if keyword == IF_KW {
                "`if let` cannot be combined with `&&` or `||`; nest an `if`"
            } else {
                "`while let` cannot be combined with `&&` or `||`; nest an `if`"
            };
            return Err(self.unexpected(L_BRACE).hint(hint));
        }
        self.finish(checkpoint.event, LET);
        Ok(())
    }

    fn match_expr(&mut self) -> Result {
        self.bump();
        self.expression(true)?;
        self.need(L_BRACE)?;
        while !self.eat(R_BRACE) {
            if self.item_boundary() {
                return self.expected(R_BRACE);
            }
            let checkpoint = self.checkpoint();
            if let Err(e) = self.arm() {
                self.recover(checkpoint, e, COMMA);
                continue;
            }
            if self.eat(COMMA)
                || self.eat(NEWLINE)
                || self.kind() == R_BRACE
                || self.implicit_close(R_BRACE)
            {
                continue;
            }
            let hint = match self.kind() {
                EQ => "assign with `:=`, or wrap a binding in `{ }`",
                _ => "separate match arms with `,` or a line break",
            };
            let error = self
                .unexpected_any(vec![COMMA.into(), NEWLINE.into()])
                .hint(hint);
            // Another arm may follow directly. Anything else belongs to the bad arm.
            if self.literal() || matches!(self.kind(), IDENT | UNDERSCORE | L_PAREN | L_BRACK) {
                self.events.push(Event::Error(error));
                continue;
            }
            let checkpoint = self.checkpoint();
            self.recover(checkpoint, error, COMMA);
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
        let hint = match self.found() {
            (_, _, "=>") => Some("match arms use `->`"),
            (PIPE, ..) => Some("or-patterns are not supported; write one arm per pattern"),
            _ => None,
        };
        self.need(THIN_ARROW).map_err(|e| e.with_hint(hint))?;
        if self.kind() == MUT_KW {
            return Err(self
                .unexpected(Expected::Expression)
                .hint("wrap the arm body in `{ }`"));
        }
        let body = self.checkpoint();
        self.statement_body(body, true)?;
        self.finish(arm, ARM);
        Ok(())
    }
}
