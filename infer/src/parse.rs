use super::*;

// Expression and type parsing share the caller's stack.
const MAX_NESTING: usize = 64;

pub(super) fn parse(src: &str) -> Result<Expr, Error> {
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
        tokens.push((&rest[..len], src.len() - rest.len()));
        rest = &rest[len..];
    }
    let mut p = Parser {
        tokens: &tokens,
        vars: Vec::new(),
        end: src.len(),
        prev_end: 0,
    };
    let (expr, _) = p.expr(0)?;
    if !p.tokens.is_empty() {
        return Err(Error::Parse);
    }
    Ok(expr)
}

struct Parser<'a> {
    tokens: &'a [(&'a str, usize)],
    vars: Vec<&'a str>,
    end: usize,
    prev_end: usize,
}

fn identifier(s: &str) -> bool {
    s.starts_with(|c: char| c.is_ascii_alphabetic() || c == '_')
        && !matches!(
            s,
            "in" | "let" | "forall" | "true" | "false" | "Int" | "Bool"
        )
}

impl<'a> Parser<'a> {
    fn offset(&self) -> usize {
        self.tokens.first().map_or(self.end, |t| t.1)
    }
    fn node(&self, start: usize, kind: ExprKind) -> Expr {
        Expr {
            span: Span {
                start,
                end: self.prev_end,
            },
            kind,
        }
    }
    fn peek(&self) -> &'a str {
        self.tokens.first().map_or("", |t| t.0)
    }
    fn eat(&mut self, s: &str) -> bool {
        if self.peek() == s {
            self.prev_end = self.offset() + s.len();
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
        let start = self.offset();
        if self.eat("let") {
            let name = self.name()?.into();
            self.need("=")?;
            let (rhs, rhs_depth) = self.expr(depth + 1)?;
            self.need("in")?;
            let (body, body_depth) = self.expr(depth + 1)?;
            return Ok((
                self.node(start, ExprKind::Let(name, rhs.into(), body.into())),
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
            return Ok((
                self.node(start, ExprKind::Lam(vec![(name, ty)], body.into())),
                body_depth,
            ));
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
            expr = self.node(start, ExprKind::App(expr.into(), vec![arg]));
        }
        Ok((expr, deepest))
    }

    fn atom(&mut self, depth: usize) -> Result<(Expr, usize), Error> {
        let start = self.offset();
        if self.eat("(") {
            let (mut e, deepest) = self.expr(depth + 1)?;
            if self.eat(":") {
                let ty = self.ty(depth + 1)?;
                e = self.node(start, ExprKind::Ann(e.into(), ty));
            }
            self.need(")")?;
            e.span = Span {
                start,
                end: self.prev_end,
            };
            return Ok((e, deepest));
        }

        let s = self.peek();
        if self.eat("true") || self.eat("false") {
            return Ok((self.node(start, ExprKind::Bool(s == "true")), depth));
        }

        if s.starts_with(|c: char| c.is_ascii_digit()) {
            self.need(s)?;
            return Ok((
                self.node(start, ExprKind::Integer(s.into(), Some("Int".into()))),
                depth,
            ));
        }

        let name = self.name()?.into();
        Ok((self.node(start, ExprKind::Var(name)), depth))
    }

    fn ty(&mut self, depth: usize) -> Result<Type, Error> {
        if depth >= MAX_NESTING {
            return Err(Error::NestingLimit);
        }
        if self.eat("forall") {
            let start = self.vars.len();
            loop {
                let name = self.name()?;
                self.vars.push(name);
                if self.eat(".") {
                    break;
                }
            }
            let body = self.ty(depth + 1)?;
            let ids = self.vars.drain(start..).map(String::from).collect();
            return Ok(Type::Forall(ids, body.into()));
        }

        let arg = if self.eat("(") {
            let t = self.ty(depth + 1)?;
            self.need(")")?;
            t
        } else if self.eat("Int") {
            Type::Name("Int".into())
        } else if self.eat("Bool") {
            Type::Name("bool".into())
        } else {
            let name = self.name()?;
            if !self.vars.contains(&name) {
                return Err(Error::UnboundVariable);
            }
            Type::Name(name.into())
        };

        Ok(if self.eat("->") {
            Type::Arrow(vec![arg], self.ty(depth + 1)?.into())
        } else {
            arg
        })
    }
}
