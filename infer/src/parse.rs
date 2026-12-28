use super::*;

// Expression and type parsing share the caller's stack.
const MAX_NESTING: usize = 64;

pub(super) fn parse(src: &str) -> Result<(Expr, usize), Error> {
    let mut rest = src;
    let mut tokens = Vec::new();
    while let Some(c) = rest.chars().next() {
        if c.is_whitespace() {
            rest = &rest[c.len_utf8()..];
            continue;
        }
        let len = if c.is_ascii_alphabetic() || c == '_' {
            rest.find(|c: char| !c.is_ascii_alphanumeric() && c != '_')
                .unwrap_or(rest.len())
        } else if c.is_ascii_digit() {
            rest.find(|c: char| !c.is_ascii_digit())
                .unwrap_or(rest.len())
        } else if rest.starts_with("->") {
            2
        } else if "\\.:()=".contains(c) {
            1
        } else {
            return Err(Error::Parse);
        };
        tokens.push(&rest[..len]);
        rest = &rest[len..];
    }
    let mut p = Parser {
        tokens: &tokens,
        vars: Vec::new(),
        next: 0,
    };
    let (expr, _) = p.expr(0)?;
    if !p.tokens.is_empty() {
        return Err(Error::Parse);
    }
    Ok((expr, p.next))
}

struct Parser<'a> {
    tokens: &'a [&'a str],
    vars: Vec<(&'a str, usize)>,
    next: usize,
}
fn identifier(s: &str) -> bool {
    s.starts_with(|c: char| c.is_ascii_alphabetic() || c == '_')
        && !matches!(
            s,
            "in" | "let" | "forall" | "true" | "false" | "Int" | "Bool"
        )
}
impl<'a> Parser<'a> {
    fn peek(&self) -> &'a str {
        self.tokens.first().copied().unwrap_or("")
    }
    fn eat(&mut self, s: &str) -> bool {
        if self.peek() == s {
            self.tokens = &self.tokens[1..];
            true
        } else {
            false
        }
    }
    fn need(&mut self, s: &str) -> Result<(), Error> {
        self.eat(s).then_some(()).ok_or(Error::Parse)
    }
    fn name(&mut self) -> Result<&'a str, Error> {
        let s = self.peek();
        if identifier(s) {
            self.need(s)?;
            Ok(s)
        } else {
            Err(Error::Parse)
        }
    }
    // Return the deepest level so each left-associated application also consumes a level.
    fn expr(&mut self, depth: usize) -> Result<(Expr, usize), Error> {
        if depth >= MAX_NESTING {
            return Err(Error::NestingLimit);
        }
        if self.eat("let") {
            let name = self.name()?.into();
            self.need("=")?;
            let (rhs, rhs_depth) = self.expr(depth + 1)?;
            self.need("in")?;
            let (body, body_depth) = self.expr(depth + 1)?;
            return Ok((
                Expr::Let(name, rhs.into(), body.into()),
                rhs_depth.max(body_depth),
            ));
        }
        if self.eat("\\") {
            let annotated = self.eat("(");
            let name = self.name()?.into();
            let ty = if annotated {
                self.need(":")?;
                let ty = self.ty(depth + 1)?;
                self.need(")")?;
                Some(ty)
            } else {
                None
            };
            self.need(".")?;
            let (body, body_depth) = self.expr(depth + 1)?;
            return Ok((Expr::Lam(name, ty, body.into()), body_depth));
        }
        let (mut expr, mut deepest) = self.atom(depth)?;
        while matches!(self.peek(), "(" | "true" | "false")
            || identifier(self.peek())
            || self.peek().starts_with(|c: char| c.is_ascii_digit())
        {
            deepest += 1;
            if deepest >= MAX_NESTING {
                return Err(Error::NestingLimit);
            }
            let (arg, arg_depth) = self.atom(depth + 1)?;
            deepest = deepest.max(arg_depth);
            expr = Expr::App(expr.into(), arg.into());
        }
        Ok((expr, deepest))
    }
    fn atom(&mut self, depth: usize) -> Result<(Expr, usize), Error> {
        if self.eat("(") {
            let (mut e, deepest) = self.expr(depth + 1)?;
            if self.eat(":") {
                e = Expr::Ann(e.into(), self.ty(depth + 1)?)
            }
            self.need(")")?;
            return Ok((e, deepest));
        }
        if self.eat("true") || self.eat("false") {
            return Ok((Expr::Lit(Ty::Bool), depth));
        }
        let s = self.peek();
        if s.starts_with(|c: char| c.is_ascii_digit()) {
            self.need(s)?;
            return Ok((Expr::Lit(Ty::Int), depth));
        }
        Ok((Expr::Var(self.name()?.into()), depth))
    }
    fn ty(&mut self, depth: usize) -> Result<Ty, Error> {
        if depth >= MAX_NESTING {
            return Err(Error::NestingLimit);
        }
        if self.eat("forall") {
            let start = self.vars.len();
            loop {
                let name = self.name()?;
                self.vars.push((name, self.next));
                self.next += 1;
                if self.eat(".") {
                    break;
                }
            }
            let body = self.ty(depth + 1)?;
            let ids = self.vars.drain(start..).map(|(_, i)| i).collect();
            return Ok(Ty::All(ids, body.into()));
        }
        let arg = if self.eat("(") {
            let t = self.ty(depth + 1)?;
            self.need(")")?;
            t
        } else if self.eat("Int") {
            Ty::Int
        } else if self.eat("Bool") {
            Ty::Bool
        } else {
            let name = self.name()?;
            Ty::Rigid(
                self.vars
                    .iter()
                    .rev()
                    .find(|(n, _)| *n == name)
                    .ok_or(Error::UnboundVariable)?
                    .1,
            )
        };
        Ok(if self.eat("->") {
            arrow(arg, self.ty(depth + 1)?)
        } else {
            arg
        })
    }
}
