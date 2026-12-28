use crate::{Diagnostic, DiagnosticKind};
use infer::hir::*;
use syntax::{ast, SyntaxKind::*, SyntaxNode as Node, TextRange};

type Result<T> = std::result::Result<T, Diagnostic>;

pub(crate) fn span(range: TextRange) -> Span {
    Span {
        start: range.start().into(),
        end: range.end().into(),
    }
}

fn unsupported(n: &Node) -> Diagnostic {
    Diagnostic {
        related: None,
        help: None,
        kind: DiagnosticKind::Unsupported,
        span: span(n.text_range()),
        message: format!("unsupported {:?}: {}", n.kind(), n.text()),
    }
}

fn name(n: Node) -> Result<String> {
    ast::Atom::cast(n.clone())
        .and_then(|a| a.name())
        .map(|t| t.to_string())
        .ok_or_else(|| unsupported(&n))
}

fn ty(n: ast::Type, vars: &[String]) -> Result<Type> {
    let missing = || unsupported(n.syntax());
    Ok(match &n {
        ast::Type::Name(a) => {
            let s = a.name().ok_or_else(missing)?.to_string();
            if !integer_type(&s) && s != "bool" && !vars.contains(&s) {
                return Err(Diagnostic {
                    related: None,
                    help: None,
                    kind: DiagnosticKind::UnboundVariable,
                    span: span(n.syntax().text_range()),
                    message: format!("unknown type {s}"),
                });
            }
            Type::Name(s)
        }
        ast::Type::Unit(_) => Type::Name("()".into()),
        ast::Type::Tuple(t) => {
            Type::Tuple(t.elements().map(|n| ty(n, vars)).collect::<Result<_>>()?)
        }
        ast::Type::Group(g) => ty(g.ty().ok_or_else(missing)?, vars)?,
        ast::Type::Arrow(arrow) => {
            let domain = arrow.domain().ok_or_else(missing)?;
            let args = match domain {
                ast::Type::Unit(_) => vec![],
                ast::Type::Tuple(t) => t.elements().map(|n| ty(n, vars)).collect::<Result<_>>()?,
                _ => vec![ty(domain, vars)?],
            };
            Type::Arrow(
                args,
                ty(arrow.codomain().ok_or_else(missing)?, vars)?.into(),
            )
        }
        ast::Type::Forall(f) => {
            let names = f.names().map(name).collect::<Result<Vec<_>>>()?;
            let mut scope = vars.to_vec();
            scope.extend_from_slice(&names);
            Type::Forall(names, ty(f.body().ok_or_else(missing)?, &scope)?.into())
        }
        _ => return Err(missing()),
    })
}

/// Lowers a parsed file to the inference module and reports unsupported forms.
pub fn lower(root: &Node) -> std::result::Result<Module, Vec<Diagnostic>> {
    let file = ast::SourceFile::cast(root.clone()).ok_or_else(|| vec![unsupported(root)])?;
    let mut functions = Vec::new();
    let mut errors = Vec::new();
    for item in file.items() {
        match item {
            ast::Item::Fn(f) => match function(f) {
                Ok(f) => functions.push(f),
                Err(e) => errors.push(e),
            },
            ast::Item::Other(n) => errors.push(unsupported(&n)),
            _ => errors.push(unsupported(root)),
        }
    }
    if errors.is_empty() {
        return Ok(Module { functions });
    }
    Err(errors)
}

fn function(f: ast::FnDef) -> Result<Function> {
    let missing = || unsupported(f.syntax());
    let fname = f.name().ok_or_else(missing)?;
    let type_params = f.generics().map(name).collect::<Result<Vec<_>>>()?;
    let mut params = Vec::new();
    for group in f.params() {
        let group = group.map_err(|n| unsupported(&n))?;
        let t = ty(group.ty().ok_or_else(missing)?, &type_params)?;
        for param in group.names() {
            params.push((name(param)?, t.clone()));
        }
    }
    let result = f
        .ret_type()
        .map(|n| ty(n, &type_params))
        .transpose()?
        .unwrap_or_else(|| Type::Name("()".into()));
    if let Some(clause) = f.clauses().next() {
        return Err(unsupported(&clause));
    }
    let body = f.body().ok_or_else(missing)?;
    Ok(Function {
        name_span: span(fname.text_range()),
        name: fname.to_string(),
        body: expr(ast::Expr::Block(body), &type_params)?,
        type_params,
        params,
        result,
    })
}

fn block(b: &ast::Block, vars: &[String]) -> Result<ExprKind> {
    let mut stmts = Vec::new();
    let mut tail = None;
    let missing = || unsupported(b.syntax());
    let mut statements = b.statements().peekable();
    while let Some(statement) = statements.next() {
        let stmt = match statement {
            ast::Statement::Bind(s) => Stmt::Bind(
                name(s.pattern().ok_or_else(missing)?)?,
                s.is_mutable(),
                expr(s.value().ok_or_else(missing)?, vars)?,
            ),
            ast::Statement::Declare(s) => Stmt::Declare(
                name(s.name().ok_or_else(missing)?)?,
                ty(s.ty().ok_or_else(missing)?, vars)?,
            ),
            ast::Statement::Store(s) => {
                let place = expr(s.place().ok_or_else(missing)?, vars)?;
                if !matches!(place.kind, ExprKind::Var(_)) {
                    return Err(unsupported(s.syntax()));
                }
                Stmt::Store(place, expr(s.value().ok_or_else(missing)?, vars)?)
            }
            ast::Statement::Expr(n) => {
                let value = expr(n, vars)?;
                if statements.peek().is_none() && !b.has_trailing_semicolon() {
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

fn expr(n: ast::Expr, vars: &[String]) -> Result<Expr> {
    use ast::Expr as A;
    use ExprKind as E;
    let syntax = n.syntax();
    let missing = || unsupported(syntax);
    let operand = |node: Option<A>| expr(node.ok_or_else(missing)?, vars).map(Box::new);
    let optional = |node: Option<A>| node.map(|n| expr(n, vars).map(Box::new)).transpose();
    let kind = match &n {
        A::Atom(atom) => {
            let token = atom.token().ok_or_else(missing)?;
            let s = token.text();
            match token.kind() {
                INTEGER => {
                    let (digits, suffix) =
                        s.split_at(s.find(|c: char| !c.is_ascii_digit()).unwrap_or(s.len()));
                    if !suffix.is_empty() && !integer_type(suffix) {
                        return Err(Diagnostic {
                            related: None,
                            help: None,
                            kind: DiagnosticKind::Parse,
                            span: span(token.text_range()),
                            message: format!("invalid integer suffix `{suffix}`"),
                        });
                    }
                    E::Integer(digits.into(), (!suffix.is_empty()).then(|| suffix.into()))
                }
                TRUE_KW | FALSE_KW => E::Bool(token.kind() == TRUE_KW),
                _ => E::Var(atom.name().ok_or_else(missing)?.to_string()),
            }
        }
        A::Unit(_) => E::Unit,
        A::Group(g) => return expr(g.expr().ok_or_else(missing)?, vars),
        A::Annotation(a) => E::Ann(operand(a.value())?, ty(a.ty().ok_or_else(missing)?, vars)?),
        A::Block(b) => block(b, vars)?,
        A::If(i) => E::If(
            operand(i.condition())?,
            operand(i.then_branch())?,
            optional(i.else_branch())?,
        ),
        A::While(w) => E::While(operand(w.condition())?, operand(w.body())?),
        A::Loop(l) => E::Loop(operand(l.body())?),
        A::Break(_) => E::Break,
        A::Continue(_) => E::Continue,
        A::Return(r) => E::Return(optional(r.value())?),
        A::Binary(b) => {
            let op = b
                .op()
                .filter(|&op| op != DOT_DOT)
                .and_then(|op| op.spelling())
                .ok_or_else(missing)?;
            E::Binary(op.into(), operand(b.lhs())?, operand(b.rhs())?)
        }
        A::Prefix(p) => {
            let op = p
                .op()
                .filter(|op| matches!(op, BANG | MINUS))
                .ok_or_else(missing)?;
            let node = p.operand().ok_or_else(missing)?;
            let negative_literal = op == MINUS && matches!(node, A::Atom(_));
            let value = expr(node, vars)?;
            match value.kind {
                E::Integer(digits, suffix) if negative_literal => {
                    E::Integer(format!("-{digits}"), suffix)
                }
                _ => E::Unary(op.spelling().unwrap().into(), value.into()),
            }
        }
        A::Call(c) => {
            let callee = c.callee().ok_or_else(missing)?;
            if callee.syntax().kind() == FIELD {
                return Err(missing());
            }
            E::App(
                expr(callee, vars)?.into(),
                c.args().map(|n| expr(n, vars)).collect::<Result<_>>()?,
            )
        }
        A::Lambda(l) => {
            let mut args = Vec::new();
            for p in l.params() {
                args.push((
                    name(p.name().ok_or_else(missing)?)?,
                    p.ty().map(|n| ty(n, vars)).transpose()?,
                ));
            }
            E::Lam(args, operand(l.body())?)
        }
        _ => return Err(missing()),
    };
    Ok(Expr {
        span: span(syntax.text_range()),
        kind,
    })
}
