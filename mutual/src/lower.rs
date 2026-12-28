use crate::{Diagnostic, DiagnosticKind, LowerKind};
use infer::hir::*;
use infer::IntTy;
use std::cell::Cell;
use syntax::{ast, SyntaxKind::*, SyntaxNode as Node};

type Result<T> = std::result::Result<T, Diagnostic>;

fn unsupported(n: &Node) -> Diagnostic {
    Diagnostic::new(
        DiagnosticKind::Lower(LowerKind::Unsupported),
        n.text_range(),
        format!("unsupported {:?}: {}", n.kind(), n.text()),
    )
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
            match s.as_str() {
                _ if vars.contains(&s) => Type::Var(s),
                "bool" => Type::Bool,
                name => Type::Int(IntTy::from_suffix(name).ok_or_else(|| {
                    Diagnostic::new(
                        DiagnosticKind::Lower(LowerKind::UnknownType),
                        n.syntax().text_range(),
                        format!("unknown type {s}"),
                    )
                })?),
            }
        }
        ast::Type::Unit(_) => Type::Unit,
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
pub(crate) fn lower(root: &Node) -> std::result::Result<Module, Vec<Diagnostic>> {
    let file = ast::SourceFile::cast(root.clone()).ok_or_else(|| vec![unsupported(root)])?;
    let mut functions = Vec::new();
    let mut errors = Vec::new();
    let ids = Cell::new(0);
    for item in file.items() {
        match item {
            ast::Item::Fn(f) => match function(f, &ids) {
                Ok(f) => functions.push(f),
                Err(e) => errors.push(e),
            },
            ast::Item::Other(n) => errors.push(unsupported(&n)),
        }
    }
    if errors.is_empty() {
        return Ok(Module { functions });
    }
    Err(errors)
}

fn function(f: ast::FnDef, ids: &Cell<usize>) -> Result<Function> {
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
        .unwrap_or(Type::Unit);
    if let Some(clause) = f.clauses().next() {
        return Err(unsupported(&clause));
    }
    let body = f.body().ok_or_else(missing)?;
    Ok(Function {
        name_span: fname.text_range(),
        name: fname.to_string(),
        body: expr(ast::Expr::Block(body), &type_params, ids)?,
        type_params,
        params,
        result,
    })
}

fn block(b: &ast::Block, vars: &[String], ids: &Cell<usize>) -> Result<ExprKind> {
    let mut stmts = Vec::new();
    let mut tail = None;
    let missing = || unsupported(b.syntax());
    let mut statements = b.statements().peekable();
    while let Some(statement) = statements.next() {
        let stmt = match statement {
            ast::Statement::Bind(s) => Stmt::Bind(
                name(s.pattern().ok_or_else(missing)?)?,
                s.is_mutable(),
                expr(s.value().ok_or_else(missing)?, vars, ids)?,
            ),
            ast::Statement::Declare(s) => Stmt::Declare(
                name(s.name().ok_or_else(missing)?)?,
                ty(s.ty().ok_or_else(missing)?, vars)?,
            ),
            ast::Statement::Store(s) => {
                let place = expr(s.place().ok_or_else(missing)?, vars, ids)?;
                if !matches!(place.kind, ExprKind::Var(_)) {
                    return Err(unsupported(s.syntax()));
                }
                Stmt::Store(place, expr(s.value().ok_or_else(missing)?, vars, ids)?)
            }
            ast::Statement::Expr(n) => {
                let value = expr(n, vars, ids)?;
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

fn expr(n: ast::Expr, vars: &[String], ids: &Cell<usize>) -> Result<Expr> {
    use ast::Expr as A;
    use ExprKind as E;
    let syntax = n.syntax();
    let missing = || unsupported(syntax);
    let operand = |node: Option<A>| expr(node.ok_or_else(missing)?, vars, ids).map(Box::new);
    let optional = |node: Option<A>| node.map(|n| expr(n, vars, ids).map(Box::new)).transpose();
    let kind = match &n {
        A::Atom(atom) => {
            let token = atom.token().ok_or_else(missing)?;
            let s = token.text();
            match token.kind() {
                INTEGER => {
                    let (digits, suffix) =
                        s.split_at(s.find(|c: char| !c.is_ascii_digit()).unwrap_or(s.len()));
                    let ty = IntTy::from_suffix(suffix);
                    if !suffix.is_empty() && ty.is_none() {
                        return Err(Diagnostic::new(
                            DiagnosticKind::Lower(LowerKind::InvalidSuffix),
                            token.text_range(),
                            format!("invalid integer suffix `{suffix}`"),
                        ));
                    }
                    E::Integer(digits.into(), ty)
                }
                TRUE_KW | FALSE_KW => E::Bool(token.kind() == TRUE_KW),
                _ => E::Var(atom.name().ok_or_else(missing)?.to_string()),
            }
        }
        A::Unit(_) => E::Unit,
        A::Group(g) => return expr(g.expr().ok_or_else(missing)?, vars, ids),
        A::Annotation(a) => E::Ann(operand(a.value())?, ty(a.ty().ok_or_else(missing)?, vars)?),
        A::Block(b) => block(b, vars, ids)?,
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
            let op = match b.op().ok_or_else(missing)? {
                PLUS_PERCENT => BinOp::WrappingAdd,
                MINUS_PERCENT => BinOp::WrappingSub,
                STAR_PERCENT => BinOp::WrappingMul,
                PLUS_PIPE => BinOp::SaturatingAdd,
                MINUS_PIPE => BinOp::SaturatingSub,
                LT_EQ => BinOp::Le,
                GT_EQ => BinOp::Ge,
                EQ_EQ => BinOp::Eq,
                BANG_EQ => BinOp::Ne,
                AMP_AMP => BinOp::And,
                PIPE_PIPE => BinOp::Or,
                PLUS => BinOp::Add,
                MINUS => BinOp::Sub,
                STAR => BinOp::Mul,
                SLASH => BinOp::Div,
                PERCENT => BinOp::Rem,
                LT => BinOp::Lt,
                GT => BinOp::Gt,
                AMP => BinOp::BitAnd,
                PIPE => BinOp::BitOr,
                CARET => BinOp::BitXor,
                LT_LT => BinOp::Shl,
                GT_GT => BinOp::Shr,
                _ => return Err(missing()),
            };
            E::Binary(op, operand(b.lhs())?, operand(b.rhs())?)
        }
        A::Prefix(p) => {
            let op = match p.op().ok_or_else(missing)? {
                BANG => UnOp::Not,
                MINUS => UnOp::Neg,
                _ => return Err(missing()),
            };
            let node = p.operand().ok_or_else(missing)?;
            let negative_literal = op == UnOp::Neg && matches!(node, A::Atom(_));
            let value = expr(node, vars, ids)?;
            match value.kind {
                E::Integer(digits, suffix) if negative_literal => {
                    E::Integer(format!("-{digits}"), suffix)
                }
                _ => E::Unary(op, value.into()),
            }
        }
        A::Call(c) => {
            let callee = c.callee().ok_or_else(missing)?;
            if callee.syntax().kind() == FIELD {
                return Err(missing());
            }
            E::App(
                expr(callee, vars, ids)?.into(),
                c.args()
                    .map(|n| expr(n, vars, ids))
                    .collect::<Result<_>>()?,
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
    let id = ExprId(ids.get());
    ids.set(id.0 + 1);
    Ok(Expr {
        id,
        span: syntax.text_range(),
        kind,
    })
}
