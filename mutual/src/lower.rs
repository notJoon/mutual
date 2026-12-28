use crate::{Diagnostic, DiagnosticKind, LowerKind};
use infer::hir::*;
use infer::IntTy;
use syntax::{ast, SyntaxKind::*, SyntaxNode as Node};

type Result<T> = std::result::Result<T, Diagnostic>;

fn unsupported(n: &Node) -> Diagnostic {
    Diagnostic::new(
        DiagnosticKind::Lower(LowerKind::Unsupported),
        n.text_range(),
        format!("unsupported {:?}: {}", n.kind(), n.text()),
    )
}

fn ungroup(mut n: Node) -> Result<Node> {
    while let Some(ast::Expr::Group(g)) = ast::Expr::cast(n.clone()) {
        n = g.expr().ok_or_else(|| unsupported(&n))?.syntax().clone();
    }
    Ok(n)
}

fn name(n: Node) -> Result<String> {
    ast::Atom::cast(n.clone())
        .and_then(|a| a.name())
        .map(|t| t.to_string())
        .ok_or_else(|| unsupported(&n))
}

fn ty(n: ast::Type) -> Result<Type> {
    let missing = || unsupported(n.syntax());
    Ok(match &n {
        ast::Type::Name(a) => {
            let token = a.name().ok_or_else(missing)?;
            Type::Name(token.to_string(), token.text_range())
        }
        ast::Type::Unit(_) => Type::Unit,
        ast::Type::Tuple(t) => Type::Tuple(t.elements().map(ty).collect::<Result<_>>()?),
        ast::Type::Group(g) => ty(g.ty().ok_or_else(missing)?)?,
        ast::Type::Arrow(arrow) => {
            let domain = arrow.domain().ok_or_else(missing)?;
            let args = match domain {
                ast::Type::Unit(_) => vec![],
                ast::Type::Tuple(t) => t.elements().map(ty).collect::<Result<_>>()?,
                _ => vec![ty(domain)?],
            };
            Type::Arrow(args, ty(arrow.codomain().ok_or_else(missing)?)?.into())
        }
        ast::Type::Forall(f) => {
            let names = f.names().map(name).collect::<Result<Vec<_>>>()?;
            Type::Forall(names, ty(f.body().ok_or_else(missing)?)?.into())
        }
        _ => return Err(missing()),
    })
}

/// Lowers a parsed file to the inference module and reports unsupported forms.
// TODO: allocation is about 64% of lowering time. Each typed-AST step allocates and frees a
// rowan red node, and HIR expressions box every child and own every name as a `String`.
// Walk the green tree or reuse cursors, and store expressions in an arena with interned
// names. Name ids overlap with the local ids of the planned CFG IR.
pub(crate) fn lower(root: &Node) -> std::result::Result<Module, Vec<Diagnostic>> {
    let file = ast::SourceFile::cast(root.clone()).ok_or_else(|| vec![unsupported(root)])?;
    let mut functions = Vec::new();
    let mut errors = Vec::new();
    let mut cx = Cx::default();
    for item in file.items() {
        match item {
            ast::Item::Fn(f) => match function(f, &mut cx) {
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

#[derive(Default)]
struct Cx {
    next: usize,
    locals: Vec<String>,
}

impl Cx {
    fn expr(&mut self, span: syntax::TextRange, kind: ExprKind) -> Expr {
        let id = self.next;
        self.next += 1;
        Expr {
            id: ExprId(id),
            span,
            kind,
        }
    }
}

fn function(f: ast::FnDef, cx: &mut Cx) -> Result<Function> {
    let missing = || unsupported(f.syntax());
    let fname = f.name().ok_or_else(missing)?;
    let type_params = f.generics().map(name).collect::<Result<Vec<_>>>()?;
    let mut params = Vec::new();
    for group in f.params() {
        let group = group.map_err(|n| unsupported(&n))?;
        let t = ty(group.ty().ok_or_else(missing)?)?;
        for param in group.names() {
            params.push((name(param)?, t.clone()));
        }
    }
    let result = f.ret_type().map(ty).transpose()?.unwrap_or(Type::Unit);
    if let Some(clause) = f.clauses().next() {
        return Err(unsupported(&clause));
    }
    let body = f.body().ok_or_else(missing)?;
    cx.locals = params.iter().map(|(n, _)| n.clone()).collect();
    Ok(Function {
        name_span: fname.text_range(),
        name: fname.to_string(),
        body: expr(ast::Expr::Block(body), cx)?,
        type_params,
        params,
        result,
    })
}

fn block(b: &ast::Block, cx: &mut Cx) -> Result<ExprKind> {
    let start = cx.locals.len();
    let mut stmts = Vec::new();
    let mut tail = None;
    let missing = || unsupported(b.syntax());
    let mut statements = b.statements().peekable();
    while let Some(statement) = statements.next() {
        let stmt = match statement {
            ast::Statement::Bind(s) => Stmt::Bind(
                name(ungroup(s.pattern().ok_or_else(missing)?)?)?,
                s.is_mutable(),
                expr(s.value().ok_or_else(missing)?, cx)?,
            ),
            ast::Statement::Declare(s) => Stmt::Declare(
                name(s.name().ok_or_else(missing)?)?,
                ty(s.ty().ok_or_else(missing)?)?,
            ),
            ast::Statement::Store(s) => {
                let target = ungroup(s.place().ok_or_else(missing)?.syntax().clone())?;
                let span = target.text_range();
                let name = name(target)?;
                Stmt::Store(
                    Place::Var { name, span },
                    expr(s.value().ok_or_else(missing)?, cx)?,
                )
            }
            ast::Statement::Expr(n) => {
                let value = expr(n, cx)?;
                if statements.peek().is_none() && !b.has_trailing_semicolon() {
                    tail = Some(value.into());
                    break;
                }
                Stmt::Expr(value)
            }
        };
        if let Stmt::Bind(n, ..) | Stmt::Declare(n, _) = &stmt {
            cx.locals.push(n.clone());
        }
        stmts.push(stmt);
    }
    cx.locals.truncate(start);
    Ok(ExprKind::Block(stmts, tail))
}

fn integer(token: &syntax::SyntaxToken, negative: bool) -> Result<ExprKind> {
    let s = token.text();
    let (digits, suffix) = s.split_at(s.find(|c: char| !c.is_ascii_digit()).unwrap_or(s.len()));
    let ty = IntTy::from_suffix(suffix);
    if !suffix.is_empty() && ty.is_none() {
        return Err(Diagnostic::new(
            DiagnosticKind::Lower(LowerKind::InvalidSuffix),
            token.text_range(),
            format!("invalid integer suffix `{suffix}`"),
        ));
    }
    let value = digits.parse::<u128>().ok().and_then(|magnitude| {
        if negative && magnitude == i128::MIN.unsigned_abs() {
            return Some(i128::MIN);
        }
        i128::try_from(magnitude)
            .ok()
            .map(|v| if negative { -v } else { v })
    });
    Ok(ExprKind::Integer { value, suffix: ty })
}

fn expr(n: ast::Expr, cx: &mut Cx) -> Result<Expr> {
    use ast::Expr as A;
    use ExprKind as E;
    let syntax = n.syntax();
    let missing = || unsupported(syntax);
    let operand = |node: Option<A>, cx: &mut Cx| expr(node.ok_or_else(missing)?, cx).map(Box::new);
    let optional =
        |node: Option<A>, cx: &mut Cx| node.map(|n| expr(n, cx).map(Box::new)).transpose();
    let kind = match &n {
        A::Atom(atom) => {
            let token = atom.token().ok_or_else(missing)?;
            match token.kind() {
                INTEGER => integer(&token, false)?,
                TRUE_KW | FALSE_KW => E::Bool(token.kind() == TRUE_KW),
                _ => E::Var(atom.name().ok_or_else(missing)?.to_string()),
            }
        }
        A::Unit(_) => E::Unit,
        A::Group(g) => return expr(g.expr().ok_or_else(missing)?, cx),
        A::Annotation(a) => E::Ann(operand(a.value(), cx)?, ty(a.ty().ok_or_else(missing)?)?),
        A::Block(b) => block(b, cx)?,
        A::If(i) => E::If(
            operand(i.condition(), cx)?,
            operand(i.then_branch(), cx)?,
            optional(i.else_branch(), cx)?,
        ),
        A::While(w) => {
            let cond = operand(w.condition(), cx)?;
            let body = operand(w.body(), cx)?;
            let span = syntax.text_range();
            let exit = cx.expr(span, E::Break);
            E::Loop(cx.expr(span, E::If(cond, body, Some(exit.into()))).into())
        }
        A::Loop(l) => E::Loop(operand(l.body(), cx)?),
        A::Break(_) => E::Break,
        A::Continue(_) => E::Continue,
        A::Return(r) => E::Return(optional(r.value(), cx)?),
        A::Binary(b) => {
            let op = match b.op().ok_or_else(missing)? {
                PLUS_PERCENT => BinOp::Arith(ArithOp::WrappingAdd),
                MINUS_PERCENT => BinOp::Arith(ArithOp::WrappingSub),
                STAR_PERCENT => BinOp::Arith(ArithOp::WrappingMul),
                PLUS_PIPE => BinOp::Arith(ArithOp::SaturatingAdd),
                MINUS_PIPE => BinOp::Arith(ArithOp::SaturatingSub),
                LT_EQ => BinOp::Cmp(CmpOp::Le),
                GT_EQ => BinOp::Cmp(CmpOp::Ge),
                EQ_EQ => BinOp::Cmp(CmpOp::Eq),
                BANG_EQ => BinOp::Cmp(CmpOp::Ne),
                AMP_AMP => BinOp::Logic(LogicOp::And),
                PIPE_PIPE => BinOp::Logic(LogicOp::Or),
                PLUS => BinOp::Arith(ArithOp::Add),
                MINUS => BinOp::Arith(ArithOp::Sub),
                STAR => BinOp::Arith(ArithOp::Mul),
                SLASH => BinOp::Arith(ArithOp::Div),
                PERCENT => BinOp::Arith(ArithOp::Rem),
                LT => BinOp::Cmp(CmpOp::Lt),
                GT => BinOp::Cmp(CmpOp::Gt),
                AMP => BinOp::Arith(ArithOp::BitAnd),
                PIPE => BinOp::Arith(ArithOp::BitOr),
                CARET => BinOp::Arith(ArithOp::BitXor),
                LT_LT => BinOp::Arith(ArithOp::Shl),
                GT_GT => BinOp::Arith(ArithOp::Shr),
                _ => return Err(missing()),
            };
            E::Binary(op, operand(b.lhs(), cx)?, operand(b.rhs(), cx)?)
        }
        A::Prefix(p) => {
            let op = match p.op().ok_or_else(missing)? {
                BANG => UnOp::Not,
                MINUS => UnOp::Neg,
                _ => return Err(missing()),
            };
            let node = p.operand().ok_or_else(missing)?;
            let token = match &node {
                A::Atom(atom) if op == UnOp::Neg => atom.token().filter(|t| t.kind() == INTEGER),
                _ => None,
            };
            match token {
                Some(token) => integer(&token, true)?,
                None => E::Unary(op, expr(node, cx)?.into()),
            }
        }
        A::Call(c) => {
            let callee = c.callee().ok_or_else(missing)?;
            if callee.syntax().kind() == FIELD {
                return Err(missing());
            }
            E::App(
                expr(callee, cx)?.into(),
                c.args().map(|n| expr(n, cx)).collect::<Result<_>>()?,
            )
        }
        A::Lambda(l) => {
            let mut args = Vec::new();
            for p in l.params() {
                args.push((
                    name(p.name().ok_or_else(missing)?)?,
                    p.ty().map(ty).transpose()?,
                ));
            }
            let start = cx.locals.len();
            cx.locals.extend(args.iter().map(|(n, _)| n.clone()));
            let body = operand(l.body(), cx)?;
            cx.locals.truncate(start);
            let captures = free_vars(&cx.locals, &args, &body);
            E::Lam {
                params: args,
                captures,
                body,
            }
        }
        _ => return Err(missing()),
    };
    Ok(cx.expr(syntax.text_range(), kind))
}
