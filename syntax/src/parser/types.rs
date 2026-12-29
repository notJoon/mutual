use super::*;

impl Parser<'_> {
    pub(super) fn ty(&mut self) -> Result<bool> {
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

    pub(super) fn borrow(&mut self) {
        if !self.eat(MUT_KW) {
            self.eat(OUT_KW);
        }
    }

    fn base_ty(&mut self) -> Result<bool> {
        let start = self.mark();
        let kind = match self.kind() {
            AMP => {
                self.bump();
                self.borrow();
                self.nested(Self::base_ty)?;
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
}
