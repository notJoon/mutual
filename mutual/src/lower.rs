use crate::{Diagnostic, DiagnosticKind};
use infer::hir::*;
use syntax::{SyntaxKind::*, SyntaxNode as Node, SyntaxToken};

type Result<T> = std::result::Result<T, Diagnostic>;

fn span(n: &Node) -> Span {
    let r = n.text_range();
    Span {
        start: u32::from(r.start()) as usize,
        end: u32::from(r.end()) as usize,
    }
}

fn unsupported(n: &Node) -> Diagnostic {
    Diagnostic {
        kind: DiagnosticKind::Unsupported,
        span: span(n),
        message: format!("unsupported {:?}: {}", n.kind(), n.text()),
    }
}

fn tokens(n: &Node) -> impl Iterator<Item = SyntaxToken> {
    n.children_with_tokens()
        .filter_map(|e| e.into_token())
        .filter(|t| !t.kind().trivia())
}

fn name(n: &Node) -> Result<String> {
    let mut ts = tokens(n);
    match ts.next() {
        Some(t) if n.kind() == ATOM && t.kind() == IDENT && ts.next().is_none() => {
            Ok(t.text().into())
        }
        _ => Err(unsupported(n)),
    }
}

fn first(n: &Node) -> Result<Node> {
    n.first_child().ok_or_else(|| unsupported(n))
}

fn ty(n: &Node, vars: &[String]) -> Result<Type> {
    let mut children = n.children();
    Ok(match n.kind() {
        ATOM => {
            let s = name(n)?;
            if !integer_type(&s) && s != "bool" && !vars.contains(&s) {
                return Err(Diagnostic {
                    kind: DiagnosticKind::UnboundVariable,
                    span: span(n),
                    message: format!("unknown type {s}"),
                });
            }
            Type::Name(s)
        }
        UNIT => Type::Name("()".into()),
        TUPLE => Type::Tuple(children.map(|n| ty(&n, vars)).collect::<Result<_>>()?),
        GROUP => ty(&first(n)?, vars)?,
        ARROW => {
            let domain = first(n)?;
            let a = match domain.kind() {
                UNIT => vec![],
                TUPLE => domain
                    .children()
                    .map(|n| ty(&n, vars))
                    .collect::<Result<_>>()?,
                _ => vec![ty(&domain, vars)?],
            };
            let b = ty(&children.nth(1).ok_or_else(|| unsupported(n))?, vars)?;
            Type::Arrow(a, b.into())
        }
        FORALL => {
            let mut nodes: Vec<_> = children.collect();
            let body = nodes.pop().ok_or_else(|| unsupported(n))?;
            let names = nodes.iter().map(name).collect::<Result<Vec<_>>>()?;
            let mut scope = vars.to_vec();
            scope.extend_from_slice(&names);
            Type::Forall(names, ty(&body, &scope)?.into())
        }
        _ => return Err(unsupported(n)),
    })
}

pub fn lower(root: &Node) -> std::result::Result<Module, Vec<Diagnostic>> {
    if root.kind() != FILE {
        return Err(vec![unsupported(root)]);
    }
    let mut functions = Vec::new();
    let mut errors = Vec::new();
    for item in root.children() {
        match function(&item) {
            Ok(f) => functions.push(f),
            Err(e) => errors.push(e),
        }
    }
    if errors.is_empty() {
        Ok(Module { functions })
    } else {
        Err(errors)
    }
}

fn function(n: &Node) -> Result<Function> {
    if n.kind() == PUB_ITEM {
        return function(&first(n)?);
    }
    if n.kind() != FN_DEF {
        return Err(unsupported(n));
    }
    let mut children = n.children();
    let fname = children.next().ok_or_else(|| unsupported(n))?;
    let mut type_params = Vec::new();
    let mut params = Vec::new();
    let mut result = Type::Name("()".into());
    let mut body = None;
    for part in children {
        match part.kind() {
            GENERICS => type_params = part.children().map(|n| name(&n)).collect::<Result<_>>()?,
            PARAMS => {
                for group in part.children() {
                    if group.kind() != PARAM_GROUP {
                        return Err(unsupported(&group));
                    }
                    let mut ns: Vec<_> = group.children().collect();
                    let t = ty(&ns.pop().ok_or_else(|| unsupported(&group))?, &type_params)?;
                    for param in ns {
                        params.push((name(&param)?, t.clone()));
                    }
                }
            }
            RET => result = ty(&first(&part)?, &type_params)?,
            BLOCK => body = Some(expr(&part, &type_params)?),
            _ => return Err(unsupported(&part)),
        }
    }
    Ok(Function {
        name_span: span(&fname),
        name: name(&fname)?,
        type_params,
        params,
        result,
        body: body.ok_or_else(|| unsupported(n))?,
    })
}

fn block(n: &Node, vars: &[String]) -> Result<ExprKind> {
    let mut stmts = Vec::new();
    let mut tail = None;
    let terminated = n
        .last_token()
        .and_then(|close| close.prev_token())
        .and_then(|prev| {
            std::iter::successors(Some(prev), |t| t.prev_token()).find(|t| !t.kind().trivia())
        })
        .is_some_and(|t| t.text() == ";");
    let mut children = n.children().peekable();
    while let Some(s) = children.next() {
        let mut ns = s.children();
        let mut next = || ns.next().ok_or_else(|| unsupported(&s));
        let stmt = match s.kind() {
            BIND | MUT_BIND => {
                Stmt::Bind(name(&next()?)?, s.kind() == MUT_BIND, expr(&next()?, vars)?)
            }
            MUT_DECL => Stmt::Declare(name(&next()?)?, ty(&next()?, vars)?),
            STORE => {
                let place = expr(&next()?, vars)?;
                if !matches!(place.kind, ExprKind::Var(_)) {
                    return Err(unsupported(&s));
                }
                Stmt::Store(place, expr(&next()?, vars)?)
            }
            _ => {
                let value = expr(&s, vars)?;
                if children.peek().is_none() && !terminated {
                    tail = Some(value.into());
                    break;
                }
                Stmt::Expr(value)
            }
        };
        stmts.push(stmt);
    }
    Ok(ExprKind::Block(stmts, tail))
}

fn expr(n: &Node, vars: &[String]) -> Result<Expr> {
    use ExprKind as E;
    let mut children = n.children();
    let mut next = || children.next().ok_or_else(|| unsupported(n));
    let make = |kind| Expr {
        span: span(n),
        kind,
    };
    let mut operand = || expr(&next()?, vars).map(Box::new);
    let kind = match n.kind() {
        ATOM => {
            let token = tokens(n).next().ok_or_else(|| unsupported(n))?;
            let s = token.text();
            match (token.kind(), s) {
                (INTEGER, _) => {
                    let (digits, suffix) =
                        s.split_at(s.find(|c: char| !c.is_ascii_digit()).unwrap_or(s.len()));
                    if !suffix.is_empty() && !integer_type(suffix) {
                        return Err(unsupported(n));
                    }
                    E::Integer(digits.into(), (!suffix.is_empty()).then(|| suffix.into()))
                }
                (_, "true" | "false") => E::Bool(s == "true"),
                _ => E::Var(name(n)?),
            }
        }
        UNIT => E::Unit,
        GROUP => return expr(&next()?, vars),
        ANNOTATION => E::Ann(operand()?, ty(&next()?, vars)?),
        BLOCK => block(n, vars)?,
        IF => E::If(
            operand()?,
            operand()?,
            children
                .next()
                .map(|n| expr(&n, vars).map(Box::new))
                .transpose()?,
        ),
        WHILE => E::While(operand()?, operand()?),
        LOOP => E::Loop(operand()?),
        BREAK => E::Break,
        CONTINUE => E::Continue,
        RETURN => E::Return(
            children
                .next()
                .map(|n| expr(&n, vars).map(Box::new))
                .transpose()?,
        ),
        BINARY | PREFIX => {
            let op: String = tokens(n).map(|t| t.text().to_owned()).collect();
            if n.kind() == PREFIX {
                if op != "!" && op != "-" {
                    return Err(unsupported(n));
                }
                let value = operand()?;
                if op == "-" && first(n)?.kind() == ATOM {
                    if let E::Integer(digits, suffix) = value.kind {
                        return Ok(make(E::Integer(format!("-{digits}"), suffix)));
                    }
                }
                E::Unary(op, value)
            } else {
                if op == ".." {
                    return Err(unsupported(n));
                }
                E::Binary(op, operand()?, operand()?)
            }
        }
        CALL => {
            let callee = next()?;
            if callee.kind() == FIELD {
                return Err(unsupported(n));
            }
            E::App(
                expr(&callee, vars)?.into(),
                children.map(|n| expr(&n, vars)).collect::<Result<_>>()?,
            )
        }
        LAMBDA => {
            let params = next()?;
            let body = expr(&next()?, vars)?;
            let mut args = Vec::new();
            for p in params.children() {
                let (param, ann) = if p.kind() == CONSTRAINT {
                    (
                        name(&first(&p)?)?,
                        Some(ty(&p.last_child().ok_or_else(|| unsupported(&p))?, vars)?),
                    )
                } else {
                    (name(&p)?, None)
                };
                args.push((param, ann));
            }
            E::Lam(args, body.into())
        }
        _ => return Err(unsupported(n)),
    };
    Ok(make(kind))
}
