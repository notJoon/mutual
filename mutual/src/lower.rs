use crate::{Diagnostic, DiagnosticKind, LowerKind};
use infer::hir::*;
use infer::IntTy;
use std::collections::{HashMap, HashSet};
use syntax::{ast, SyntaxKind, SyntaxKind::*, SyntaxNode as Node, TextRange};

type Result<T> = std::result::Result<T, Diagnostic>;

// The listed fields of a struct literal or pattern, each with its declaration index.
type Listed = Vec<(usize, Node)>;

fn unsupported(n: &Node) -> Diagnostic {
    let has = |kind| n.children_with_tokens().any(|x| x.kind() == kind);
    let message = match n.kind() {
        ATOM if has(STRING) => "string literals are not supported",
        BINARY | PREFIX if has(DOT_DOT) => "ranges are only supported in `for` loops",
        TRAIT => "traits are not supported yet",
        IMPL if has(FOR_TYPE) => "trait implementations are not supported yet",
        IMPL => "this `impl` target is not supported",
        IMPORT => "imports are not supported yet",
        WHERE => "`where` clauses are not supported yet",
        FROM => "`from` clauses are not supported yet",
        USE => "`use` clauses are not supported yet",
        SPECIALIZE => "explicit type arguments are not supported yet",
        CONSTRAINT => "trait bounds are not supported here",
        _ => "this syntax is not supported",
    };
    unsupported_at(n.text_range(), message)
}

fn unsupported_at(span: TextRange, message: impl Into<String>) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Lower(LowerKind::Unsupported), span, message)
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

/// Lowers a parsed file to the inference module and reports unsupported forms.
// TODO: allocation is about 64% of lowering time. Each typed-AST step allocates and frees a
// rowan red node, and HIR expressions box every child and own every name as a `String`.
// Walk the green tree or reuse cursors, and store expressions in an arena with interned
// names. Name ids overlap with the local ids of the planned CFG IR.
pub(crate) fn lower(root: &Node) -> std::result::Result<Module, Vec<Diagnostic>> {
    Cx::default().declarations(root)
}

// Declared in an outer scope ahead of the first input. Its names start with `%`, so a module can
// declare the same names, and each such declaration shadows only its own name.
const PRELUDE: &str = "copy enum Option<a> { None, Some(a) }";

fn is_prelude(shape: &Shape) -> bool {
    matches!(shape, Shape::Variant(n) if is_internal(n))
}

#[derive(Clone, Default)]
pub(crate) struct Cx {
    data_params: HashMap<String, Vec<bool>>,
    // The type parameters and field types of each struct.
    records: HashMap<String, (Vec<String>, Vec<Type>)>,
    shapes: HashMap<String, Shape>,
    in_repl_body: bool,
    next: usize,
    locals: Vec<String>,
    // The variant names of each enum in declaration order.
    enums: HashMap<String, Vec<String>>,
    // The `T::f` path of every method, recorded before any body is lowered.
    methods: HashSet<String>,
    // Prelude type names that no declaration has shadowed, with their internal names.
    prelude_types: HashMap<String, String>,
    // Type variables in scope, which shadow the prelude.
    type_vars: Vec<String>,
    // Whether `prelude` has run, which happens once before the first input.
    prelude_declared: bool,
}

impl Cx {
    pub(crate) fn declarations(
        &mut self,
        root: &Node,
    ) -> std::result::Result<Module, Vec<Diagnostic>> {
        self.in_repl_body = false;
        let file = ast::SourceFile::cast(root.clone()).ok_or_else(|| vec![unsupported(root)])?;
        let mut functions = Vec::new();
        let mut errors = Vec::new();
        let locals = std::mem::take(&mut self.locals);
        let mut data = Vec::from_iter(self.prelude());
        for item in file.items() {
            self.shadow_prelude(&item);
        }
        for item in file.items() {
            if let ast::Item::Other(n) = item {
                if matches!(n.kind(), STRUCT | ENUM) {
                    match self.data(&n, false) {
                        Ok(d) => data.push(d),
                        Err(e) => errors.push(e),
                    }
                }
            }
        }
        // The target of each `impl` in source order. `methods` reports an unsupported target.
        let mut targets = Vec::new();
        for item in file.items() {
            if let ast::Item::Other(n) = item {
                if n.kind() == IMPL {
                    let target = self.impl_target(&n);
                    if let Err(e) = self.method_paths(&n, target.as_ref().ok()) {
                        errors.push(e);
                    }
                    targets.push(target);
                }
            }
        }
        // Bodies are lowered only against declaration tables that describe every declaration.
        if !errors.is_empty() {
            self.locals = locals;
            return Err(errors);
        }
        let mut targets = targets.into_iter();
        for item in file.items() {
            match item {
                ast::Item::Fn(f) => match function(f, self, None) {
                    Ok(f) => functions.push(f),
                    Err(e) => errors.push(e),
                },
                ast::Item::Other(n) if matches!(n.kind(), STRUCT | ENUM) => {}
                ast::Item::Other(n) if n.kind() == IMPL => {
                    let target = targets.next().expect("each impl has a target");
                    if let Err(e) = self.methods(&n, target, &mut functions) {
                        errors.push(e);
                    }
                }
                ast::Item::Other(n) => errors.push(unsupported(&n)),
            }
        }
        self.locals = locals;
        if errors.is_empty() {
            return Ok(Module { functions, data });
        }
        Err(errors)
    }

    /// Declares the prelude the first time it is called.
    // FIXME: the prelude is a fixed source string declared in lowering. Once `use` exists, make it
    // an implicit lowest-priority import (see ROADMAP "변형 이름과 prelude").
    pub(crate) fn prelude(&mut self) -> Option<Data> {
        if std::mem::replace(&mut self.prelude_declared, true) {
            return None;
        }
        let root = syntax::parse_file(PRELUDE).syntax();
        let node = root.first_child()?;
        Some(self.data(&node, true).expect("the prelude is well formed"))
    }

    // Hides each prelude name that an item declares, before any declaration is lowered, so the
    // shadowing covers the whole input. A function shadows a prelude constructor, and a struct
    // or enum shadows a prelude type and constructors.
    fn shadow_prelude(&mut self, item: &ast::Item) {
        let mut constructors = Vec::new();
        match item {
            ast::Item::Fn(f) => constructors.extend(f.name().map(|n| n.to_string())),
            ast::Item::Other(n) if matches!(n.kind(), STRUCT | ENUM) => {
                let (_, Some(head), parts) = data_parts(n) else {
                    return;
                };
                let head = path(&head);
                self.prelude_types.remove(&head);
                if n.kind() == STRUCT {
                    constructors.push(head);
                }
                constructors.extend(parts.filter_map(|p| variant_head(&p)).map(|h| path(&h)));
            }
            ast::Item::Other(_) => {}
        }
        for name in constructors {
            if self.shapes.get(&name).is_some_and(is_prelude) {
                self.shapes.remove(&name);
            }
        }
    }

    // Returns the declaration a type name refers to. A type variable shadows the prelude.
    fn type_name(&self, name: &str) -> String {
        match self.prelude_types.get(name) {
            Some(id) if !self.type_vars.iter().any(|v| v == name) => id.clone(),
            _ => name.to_owned(),
        }
    }

    pub(crate) fn statements(&mut self, node: &Node) -> Result<Expr> {
        self.in_repl_body = true;
        self.type_vars.clear();
        let Some(ast::Expr::Block(block)) = ast::Expr::cast(node.clone()) else {
            return Err(unsupported(node));
        };
        let kind = block_contents(&block, self)?;
        Ok(self.expr(node.text_range(), kind))
    }

    fn ty(&mut self, n: ast::Type) -> Result<Type> {
        let missing = || unsupported(n.syntax());
        Ok(match &n {
            ast::Type::Name(a) => {
                let token = a.name().ok_or_else(missing)?;
                Type::Name(self.type_name(token.text()), token.text_range())
            }
            ast::Type::Other(node) if node.kind() == APPLY => {
                let head = node.first_child().ok_or_else(missing)?;
                Type::Apply(
                    self.type_name(&name(head.clone())?),
                    head.text_range(),
                    node.children()
                        .skip(1)
                        .map(|n| self.node_ty(n))
                        .collect::<Result<_>>()?,
                )
            }
            ast::Type::Other(node) if node.kind() == PREFIX => Type::Ref(
                borrow_mode(node)?,
                self.node_ty(first(node)?)?.into(),
                node.text_range(),
            ),
            ast::Type::Other(node) if node.kind() == ARRAY_TYPE && node.children().count() == 2 => {
                Type::Array {
                    element: self.node_ty(first(node)?)?.into(),
                    len: array_len(&last(node)?)?,
                }
            }
            ast::Type::Unit(_) => Type::Unit,
            ast::Type::Tuple(t) => {
                Type::Tuple(t.elements().map(|t| self.ty(t)).collect::<Result<_>>()?)
            }
            ast::Type::Group(g) => self.ty(g.ty().ok_or_else(missing)?)?,
            ast::Type::Arrow(arrow) => {
                let domain = arrow.domain().ok_or_else(missing)?;
                let args = match domain {
                    ast::Type::Unit(_) => vec![],
                    ast::Type::Tuple(t) => {
                        t.elements().map(|t| self.ty(t)).collect::<Result<_>>()?
                    }
                    _ => vec![self.ty(domain)?],
                };
                Type::Arrow(args, self.ty(arrow.codomain().ok_or_else(missing)?)?.into())
            }
            ast::Type::Forall(f) => {
                let mut names = Vec::new();
                for binder in f.binders() {
                    if binder.kind() == CONSTRAINT {
                        return Err(unsupported_at(
                            binder.text_range(),
                            "bounds on `for<..>` binders are not supported yet",
                        ));
                    }
                    let var = name(binder.clone())?;
                    if names.contains(&var) {
                        return Err(duplicate_type_variable(&binder, &var));
                    }
                    names.push(var);
                }
                let scope = self.type_vars.len();
                self.type_vars.extend_from_slice(&names);
                let body = self.ty(f.body().ok_or_else(missing)?);
                self.type_vars.truncate(scope);
                Type::Forall(names, body?.into())
            }
            _ => return Err(missing()),
        })
    }

    fn node_ty(&mut self, n: Node) -> Result<Type> {
        self.ty(ast::Type::cast(n.clone()).ok_or_else(|| unsupported(&n))?)
    }

    fn id(&mut self) -> ExprId {
        let id = self.next;
        self.next += 1;
        ExprId(id)
    }

    fn parameters<T>(&mut self, ps: Vec<(String, T)>) -> Params<T> {
        let first = ExprId(self.next);
        self.next += ps.len();
        Bound(first, ps)
    }

    fn expr(&mut self, span: syntax::TextRange, kind: ExprKind) -> Expr {
        Expr {
            id: self.id(),
            span,
            kind,
        }
    }
}

// Splits a struct or enum into its grade, its name, and the generics, fields, and variants that
// follow the name.
fn data_parts(n: &Node) -> (infer::Grade, Option<Node>, impl Iterator<Item = Node>) {
    let mut parts = n.children().peekable();
    let grade = match parts.peek().and_then(Node::first_token).map(|t| t.kind()) {
        Some(COPY_KW) => Some(infer::Grade::Copy),
        Some(LINEAR_KW) => Some(infer::Grade::Linear),
        _ => None,
    };
    if grade.is_some() {
        parts.next();
    }
    let head = parts.next();
    (grade.unwrap_or(infer::Grade::Affine), head, parts)
}

// Returns the name of a variant, with or without a payload, or `None` for another part.
fn variant_head(part: &Node) -> Option<Node> {
    match part.kind() {
        APPLY => part.first_child(),
        ATOM => Some(part.clone()),
        _ => None,
    }
}

fn generic(n: &Node, type_params: &mut Vec<String>, ord: &mut Vec<String>) -> Result<()> {
    let param = if n.kind() == CONSTRAINT
        && n.last_child().and_then(|v| name(v).ok()).as_deref() == Some("Ord")
    {
        let p = name(first(n)?)?;
        ord.push(p.clone());
        p
    } else {
        name(n.clone())?
    };
    if type_params.contains(&param) {
        return Err(duplicate_type_variable(n, &param));
    }
    type_params.push(param);
    Ok(())
}

fn duplicate_type_variable(n: &Node, var: &str) -> Diagnostic {
    let message = format!("type variable `{var}` is declared more than once");
    invalid(infer::ErrorKind::DuplicateConstructor, n, message)
}

fn borrow_mode(n: &Node) -> Result<Mode> {
    let has = |kind| n.children_with_tokens().any(|x| x.kind() == kind);
    if !has(AMP) || has(OUT_KW) {
        return Err(unsupported(n));
    }
    Ok(if has(MUT_KW) { Mode::Mut } else { Mode::Shared })
}

fn function(
    f: ast::FnDef,
    cx: &mut Cx,
    owner: Option<(&Type, &[String], &str)>,
) -> Result<Function> {
    let missing = || unsupported(f.syntax());
    let fname = f.name().ok_or_else(missing)?;
    let mut type_params = owner.map_or_else(Vec::new, |(_, p, _)| p.to_vec());
    let mut ord = Vec::new();
    for n in f.generics() {
        generic(&n, &mut type_params, &mut ord)?;
    }
    cx.type_vars.clone_from(&type_params);
    let mut receiver = None;
    let mut params = Vec::new();
    for group in f.params() {
        let group = match group {
            Ok(g) => g,
            Err(n)
                if (n.kind() == ATOM && n.text() == "self" || n.kind() == PREFIX)
                    && params.is_empty()
                    && owner.is_some() =>
            {
                let ty = owner.unwrap().0.clone();
                let (kind, ty) = if n.kind() == PREFIX {
                    let mode = borrow_mode(&n)?;
                    (
                        Receiver::View(mode),
                        Type::Ref(mode, ty.into(), n.text_range()),
                    )
                } else {
                    (Receiver::Value, ty)
                };
                params.push(("self".into(), ty));
                receiver = Some(kind);
                continue;
            }
            Err(n) => return Err(unsupported(&n)),
        };
        let t = cx.ty(group.ty().ok_or_else(missing)?)?;
        for param in group.names() {
            params.push((name(param)?, t.clone()));
        }
    }
    let result = f
        .ret_type()
        .map(|t| cx.ty(t))
        .transpose()?
        .unwrap_or(Type::Unit);
    if let Some(clause) = f.clauses().next() {
        return Err(unsupported(&clause));
    }
    let body = f.body().ok_or_else(missing)?;
    cx.locals = params.iter().map(|(n, _)| n.clone()).collect();
    Ok(Function {
        name_span: fname.text_range(),
        name: match owner {
            Some((_, _, id)) => format!("{id}::{fname}"),
            None => fname.to_string(),
        },
        public: f.is_public(),
        receiver,
        ord,
        body: expr(ast::Expr::Block(body), cx)?,
        type_params,
        params: cx.parameters(params),
        result: Some(result),
    })
}

fn block(b: &ast::Block, cx: &mut Cx) -> Result<ExprKind> {
    let start = cx.locals.len();
    let result = block_contents(b, cx);
    cx.locals.truncate(start);
    result
}

fn block_contents(b: &ast::Block, cx: &mut Cx) -> Result<ExprKind> {
    let mut stmts = Vec::new();
    let mut tail = None;
    let missing = || unsupported(b.syntax());
    let mut statements = b.statements().peekable();
    while let Some(statement) = statements.next() {
        let stmt = match statement {
            ast::Statement::Bind(s) => {
                let n = ungroup(s.pattern().ok_or_else(missing)?)?;
                let mut value = expr(s.value().ok_or_else(missing)?, cx)?;
                if let Some(ty) = s.ty() {
                    let ty = cx.ty(ty)?;
                    value = cx.expr(value.span, ExprKind::Ann(value.into(), ty));
                }
                match cx.pattern(&n)? {
                    Pattern::Any(Some(name)) => Stmt::Bind(name, s.is_mutable(), value),
                    p => {
                        cx.declare(&p);
                        Stmt::Destructure(p, n.text_range(), value)
                    }
                }
            }
            ast::Statement::Declare(s) => Stmt::Declare(
                Bound(cx.id(), name(s.name().ok_or_else(missing)?)?),
                cx.ty(s.ty().ok_or_else(missing)?)?,
            ),
            ast::Statement::Store(s) => store(&s, cx)?,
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
            cx.locals.push(n.1.clone());
        }
        stmts.push(stmt);
    }
    Ok(ExprKind::Block(stmts, tail))
}

// Lowers `p op= e` to `p := p op e`, which evaluates `p` twice, so its indices must be free of
// side effects.
fn store(s: &ast::Store, cx: &mut Cx) -> Result<Stmt> {
    let missing = || unsupported(s.syntax());
    let place = s.place().ok_or_else(missing)?;
    let value = s.value().ok_or_else(missing)?;
    let Some(op) = s.compound_op() else {
        return Ok(Stmt::Store(expr(place, cx)?, expr(value, cx)?));
    };
    if !cx.is_place(place.syntax()) {
        let message = "compound assignment needs a place without side effects in its indices";
        let help = "bind the index to a name first, as in `i = f(); a[i] += 1`";
        return Err(unsupported_at(place.syntax().text_range(), message).help(help));
    }
    let op = compound_op(op).and_then(bin_op).ok_or_else(missing)?;
    let target = expr(place.clone(), cx)?;
    let current = expr(place, cx)?;
    let value = expr(value, cx)?;
    let span = s.syntax().text_range();
    let sum = ExprKind::Binary(op, current.into(), value.into());
    Ok(Stmt::Store(target, cx.expr(span, sum)))
}

// Returns the operator that a compound assignment applies, as `PLUS` for `PLUS_EQ`.
fn compound_op(kind: SyntaxKind) -> Option<SyntaxKind> {
    Some(match kind {
        PLUS_EQ => PLUS,
        MINUS_EQ => MINUS,
        STAR_EQ => STAR,
        SLASH_EQ => SLASH,
        PERCENT_EQ => PERCENT,
        AMP_EQ => AMP,
        PIPE_EQ => PIPE,
        CARET_EQ => CARET,
        LT_LT_EQ => LT_LT,
        GT_GT_EQ => GT_GT,
        _ => return None,
    })
}

fn bin_op(kind: SyntaxKind) -> Option<BinOp> {
    Some(match kind {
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
        _ => return None,
    })
}

fn match_arm(
    node: Node,
    guard: Option<ast::Expr>,
    body: ast::Statement,
    cx: &mut Cx,
) -> Result<Arm> {
    if node.descendants().any(|n| n.kind() == ARRAY) {
        let message = "array patterns are unsupported in pattern tests";
        return Err(unsupported_at(node.text_range(), message));
    }
    let pat = cx.pattern(&node)?;
    let start = cx.locals.len();
    cx.declare(&pat);
    let result = (|| {
        let guard = guard.map(|g| expr(g, cx)).transpose()?;
        let body = match body {
            ast::Statement::Expr(e) => expr(e, cx)?,
            ast::Statement::Store(s) => {
                let stmt = store(&s, cx)?;
                cx.expr(s.syntax().text_range(), ExprKind::Block(vec![stmt], None))
            }
            _ => return Err(unsupported(&node)),
        };
        Ok(Arm(pat, guard, body))
    })();
    cx.locals.truncate(start);
    result
}

enum Fallback {
    Else(ast::Expr),
    Unit,
    Break,
}

fn let_match(
    test: ast::Let,
    body: Option<ast::Expr>,
    fallback: Fallback,
    cx: &mut Cx,
) -> Result<ExprKind> {
    use ExprKind as E;
    let missing = || unsupported(test.syntax());
    let subject = expr(test.value().ok_or_else(missing)?, cx)?;
    let mut arm = match_arm(
        test.pattern().ok_or_else(missing)?,
        None,
        ast::Statement::Expr(body.ok_or_else(missing)?),
        cx,
    )?;
    let span = test
        .syntax()
        .first_token()
        .ok_or_else(missing)?
        .text_range();
    let discard = Pattern::Discard(cx.id(), span);
    let other = match fallback {
        Fallback::Else(branch) => expr(branch, cx)?,
        Fallback::Unit => {
            arm.2 = cx.expr(arm.2.span, E::Ann(arm.2.into(), Type::Unit));
            cx.expr(span, E::Unit)
        }
        Fallback::Break => cx.expr(span, E::Break),
    };
    Ok(E::Match(
        subject.into(),
        vec![arm, Arm(discard, None, other)],
    ))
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

fn array_len(node: &Node) -> Result<usize> {
    let text = node.text().to_string();
    let (digits, suffix) = text.split_at(
        text.find(|c: char| !c.is_ascii_digit())
            .unwrap_or(text.len()),
    );
    if digits.is_empty() {
        let message = "array length must be an integer literal";
        return Err(invalid(infer::ErrorKind::Mismatch, node, message));
    }
    if !suffix.is_empty() && suffix != "usize" {
        let message = format!("array length has type `usize`, but its suffix is `{suffix}`");
        return Err(invalid(infer::ErrorKind::Mismatch, node, message));
    }
    digits.parse::<usize>().map_err(|_| {
        let message = format!("array length `{digits}` does not fit `usize`");
        invalid(infer::ErrorKind::IntegerOutOfRange, node, message)
    })
}

fn for_loop(n: &Node, cx: &mut Cx) -> Result<ExprKind> {
    let pat = cx.pattern(&first(n)?)?;
    let head = ungroup(n.children().nth(1).ok_or_else(|| unsupported(n))?)?;
    let (source, end) = match ast::Expr::cast(head.clone()) {
        Some(ast::Expr::Binary(b)) if b.op() == Some(DOT_DOT) => {
            let start = b.lhs().ok_or_else(|| unsupported(&head))?;
            let end = b.rhs().ok_or_else(|| unsupported(&head))?;
            (expr(start, cx)?, Some(Box::new(expr(end, cx)?)))
        }
        _ => (node_expr(head, cx)?, None),
    };
    let mark = cx.locals.len();
    cx.declare(&pat);
    let body = node_expr(last(n)?, cx)?;
    cx.locals.truncate(mark);
    Ok(ExprKind::For(Box::new(ForLoop {
        pat,
        element: cx.id(),
        source: source.into(),
        end,
        body: body.into(),
    })))
}

fn sequence(n: &Node, cx: &mut Cx) -> Result<ExprKind> {
    use ExprKind as E;
    Ok(match n.kind() {
        INDEX => E::Index {
            base: node_expr(first(n)?, cx)?.into(),
            index: node_expr(last(n)?, cx)?.into(),
        },
        REPEAT => E::Repeat {
            element: node_expr(first(n)?, cx)?.into(),
            len: array_len(&last(n)?)?,
        },
        ARRAY | TUPLE => E::Make(
            if n.kind() == ARRAY {
                Shape::Array
            } else {
                Shape::Tuple
            },
            n.children()
                .enumerate()
                .map(|(i, n)| Ok((i, node_expr(n, cx)?)))
                .collect::<Result<_>>()?,
        ),
        _ => unreachable!(),
    })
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
                IDENT | SELF_KW => cx.name_expr(syntax)?,
                _ => return Err(missing()),
            }
        }
        A::Unit(_) => E::Unit,
        A::Group(g) => return expr(g.expr().ok_or_else(missing)?, cx),
        A::Annotation(a) => {
            let value = operand(a.value(), cx)?;
            let ty = cx.ty(a.ty().ok_or_else(missing)?)?;
            return Ok(cx.expr(value.span, E::Ann(value, ty)));
        }
        A::Block(b) => block(b, cx)?,
        A::If(i) => {
            if let Some(test) = i.test() {
                let fallback = i.else_branch().map_or(Fallback::Unit, Fallback::Else);
                let_match(test, i.then_branch(), fallback, cx)?
            } else {
                E::If(
                    operand(i.condition(), cx)?,
                    operand(i.then_branch(), cx)?,
                    optional(i.else_branch(), cx)?,
                )
            }
        }
        A::While(w) => {
            let span = syntax.text_range();
            let body = if let Some(test) = w.test() {
                let_match(test, w.body(), Fallback::Break, cx)?
            } else {
                let cond = operand(w.condition(), cx)?;
                let body = operand(w.body(), cx)?;
                let exit = cx.expr(span, E::Break);
                E::If(cond, body, Some(exit.into()))
            };
            E::Loop(cx.expr(span, body).into())
        }
        A::Loop(l) => E::Loop(operand(l.body(), cx)?),
        A::Break(_) => E::Break,
        A::Continue(_) => E::Continue,
        A::Return(_) if cx.in_repl_body => {
            return Err(Diagnostic::new(
                DiagnosticKind::Entry(crate::EntryKind::ReturnOutsideLambda),
                syntax.text_range(),
                "return is only available inside a lambda",
            ));
        }
        A::Return(r) => E::Return(optional(r.value(), cx)?),
        A::Binary(b) => {
            let op = b.op().and_then(bin_op).ok_or_else(missing)?;
            E::Binary(op, operand(b.lhs(), cx)?, operand(b.rhs(), cx)?)
        }
        A::Prefix(p) if p.op() == Some(AMP) => {
            E::Borrow(borrow_mode(syntax)?, operand(p.operand(), cx)?)
        }
        A::Prefix(p) if p.op() == Some(STAR) => E::Deref(operand(p.operand(), cx)?),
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
        A::Call(c) => call(c, syntax, cx)?,
        A::Other(n) if n.kind() == RECORD => cx.record(n)?,
        A::Other(n) if n.kind() == FIELD => E::Field(
            node_expr(first(n)?, cx)?.into(),
            last(n)?.text().to_string(),
        ),
        A::Other(n) if matches!(n.kind(), ARRAY | REPEAT | INDEX | TUPLE) => sequence(n, cx)?,
        A::Other(n) if n.kind() == FOR => for_loop(n, cx)?,
        A::Other(n) if n.kind() == MATCH => {
            let subject = node_expr(first(n)?, cx)?;
            let mut arms = Vec::new();
            for node in n.children().skip(1) {
                let missing = || unsupported(&node);
                let arm = ast::Arm::cast(node.clone()).ok_or_else(missing)?;
                arms.push(match_arm(
                    arm.pattern().ok_or_else(missing)?,
                    arm.guard(),
                    arm.body().ok_or_else(missing)?,
                    cx,
                )?);
            }
            E::Match(subject.into(), arms)
        }
        A::Lambda(l) => {
            let mut args = Vec::new();
            for p in l.params() {
                args.push((
                    name(p.name().ok_or_else(missing)?)?,
                    p.ty().map(|t| cx.ty(t)).transpose()?,
                ));
            }
            let start = cx.locals.len();
            cx.locals.extend(args.iter().map(|(n, _)| n.clone()));
            let in_repl_body = std::mem::take(&mut cx.in_repl_body);
            let body = operand(l.body(), cx)?;
            cx.in_repl_body = in_repl_body;
            cx.locals.truncate(start);
            let captures = free_vars(&cx.locals, &args, &body);
            E::Lam {
                params: cx.parameters(args),
                captures,
                body,
            }
        }
        _ => return Err(missing()),
    };
    Ok(cx.expr(syntax.text_range(), kind))
}

// Lowers a method call, a variant with a payload, or a function application.
fn call(c: &ast::Call, syntax: &Node, cx: &mut Cx) -> Result<ExprKind> {
    use ExprKind as E;
    let callee = c.callee().ok_or_else(|| unsupported(syntax))?;
    let node = callee.syntax();
    let method = node
        .last_child()
        .filter(|_| node.kind() == FIELD)
        .and_then(ast::Atom::cast)
        .and_then(|field| field.name());
    if let Some(method) = method {
        let mut args = vec![node_expr(first(node)?, cx)?];
        for arg in c.args() {
            args.push(expr(arg, cx)?);
        }
        return Ok(E::Method(method.to_string(), args, method.text_range()));
    }
    let constructor = match node.kind() {
        ATOM => {
            let p = path(node);
            cx.constructor(node, &p)?.map(|shape| (shape, p))
        }
        _ => None,
    };
    let Some((shape, p)) = constructor else {
        return Ok(E::App(
            expr(callee, cx)?.into(),
            c.args().map(|n| expr(n, cx)).collect::<Result<_>>()?,
        ));
    };
    if c.args().next().is_none() {
        let message = format!("variant `{p}` is called with no arguments");
        let d = invalid(infer::ErrorKind::ArityMismatch, syntax, message);
        return Err(d.help(format!("write `{p}` without parentheses")));
    }
    Ok(E::Make(
        shape,
        c.args()
            .enumerate()
            .map(|(i, a)| Ok((i, expr(a, cx)?)))
            .collect::<Result<_>>()?,
    ))
}

// Returns the function that an `impl` member declares, under its `pub` if it has one.
fn member(method: &Node) -> Result<Node> {
    match method.kind() {
        PUB_ITEM => first(method),
        _ => Ok(method.clone()),
    }
}

fn first(n: &Node) -> Result<Node> {
    n.first_child().ok_or_else(|| unsupported(n))
}

fn last(n: &Node) -> Result<Node> {
    n.last_child().ok_or_else(|| unsupported(n))
}

fn node_expr(n: Node, cx: &mut Cx) -> Result<Expr> {
    expr(
        ast::Expr::cast(n.clone()).ok_or_else(|| unsupported(&n))?,
        cx,
    )
}

fn path(n: &Node) -> String {
    n.children_with_tokens()
        .filter(|e| !e.kind().is_trivia())
        .map(|e| e.to_string())
        .collect()
}

// Splits `T::name` into its owner and item, or returns `None` for a path of another length.
fn split_qualified(p: &str) -> Option<(&str, &str)> {
    p.split_once("::").filter(|(_, item)| !item.contains("::"))
}

// Replaces the type parameters of a declared field type with `args` at a use site. A name bound
// by an inner `for<..>` stays, and any other name becomes `Apply`, so it means the declared type
// even where the use site has a type variable of the same name.
fn instantiate(t: &Type, params: &[String], args: &[Type], bound: &[String]) -> Type {
    t.map(&mut |t| match t {
        Type::Name(n, _) if bound.contains(n) || Type::is_primitive(n) => Some(t.clone()),
        Type::Name(n, span) => Some(match params.iter().position(|p| p == n) {
            Some(i) => args[i].clone(),
            None => Type::Apply(n.clone(), *span, Vec::new()),
        }),
        Type::Forall(names, body) => {
            let inner = [bound, names].concat();
            let body = instantiate(body, params, args, &inner);
            Some(Type::Forall(names.clone(), body.into()))
        }
        _ => None,
    })
}

fn invalid(kind: infer::ErrorKind, n: &Node, message: impl Into<String>) -> Diagnostic {
    invalid_at(kind, n.text_range(), message)
}

fn invalid_at(kind: infer::ErrorKind, span: TextRange, message: impl Into<String>) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Type(kind), span, message)
}

impl Cx {
    /// Brings every name bound by `pat` into scope.
    fn declare(&mut self, pat: &Pattern) {
        let mut names = Vec::new();
        pat.bindings(&mut names);
        self.locals.extend(names.into_iter().map(str::to_owned));
    }

    fn data(&mut self, n: &Node, prelude: bool) -> Result<Data> {
        use infer::ErrorKind::*;
        self.type_vars.clear();
        let mark = if prelude { "%" } else { "" };
        let (grade, head, parts) = data_parts(n);
        let head = head.ok_or_else(|| unsupported(n))?;
        let id = format!("{mark}{}", name(head.clone())?);
        if self.data_params.contains_key(&id) || id == "Box" {
            let message = format!("type `{id}` is defined more than once");
            return Err(invalid(DuplicateConstructor, &head, message));
        }
        let mut params = Vec::new();
        let mut ord = Vec::new();
        let mut constructors = Vec::new();
        let mut labels = Vec::new();
        let mut fields = Vec::new();
        let mut variants = Vec::new();
        // The tables change only after the whole declaration is valid, so a rejected declaration
        // leaves no constructor that lowering could reach without its type.
        let mut names = Vec::new();
        let mut declare = |label: String, at: &Node, shadowed: &HashMap<String, Shape>| {
            if shadowed.contains_key(&label) || names.contains(&label) {
                let message = format!("constructor `{label}` is defined more than once");
                return Err(invalid(DuplicateConstructor, at, message));
            }
            names.push(label);
            Ok(())
        };
        for part in parts {
            match part.kind() {
                GENERICS => {
                    for param in part.children() {
                        generic(&param, &mut params, &mut ord)?;
                    }
                    self.type_vars.clone_from(&params);
                }
                CONSTRAINT => {
                    let field = first(&part)?;
                    let label = name(field.clone())?;
                    if labels.contains(&label) {
                        let message = format!("duplicate field `{label}`");
                        return Err(invalid(DuplicateField, &field, message));
                    }
                    labels.push(label);
                    fields.push(self.node_ty(last(&part)?)?);
                }
                _ => {
                    let head = variant_head(&part).ok_or_else(|| unsupported(&part))?;
                    let label = name(head.clone())?;
                    // FIXME: every variant name is put in module scope, as if each enum had an
                    // implicit `use E::*`, so variant names must be unique per module. With modules
                    // and `use`, keep variants under `E::` by default and bring them in with `use`
                    // (see ROADMAP "변형 이름과 prelude").
                    declare(label.clone(), &head, &self.shapes)?;
                    let internal = format!("{mark}{label}");
                    variants.push(internal.clone());
                    let shape = Shape::Variant(internal);
                    constructors.push((
                        shape,
                        part.children()
                            .skip(1)
                            .map(|n| self.node_ty(n))
                            .collect::<Result<_>>()?,
                    ));
                }
            }
        }
        if n.kind() == STRUCT {
            declare(id.clone(), &head, &self.shapes)?;
            self.records
                .insert(id.clone(), (params.clone(), fields.clone()));
            constructors.push((Shape::Record(id.clone(), labels), fields));
        } else {
            self.enums.insert(id.clone(), variants);
        }
        for (name, (shape, _)) in names.into_iter().zip(&constructors) {
            self.shapes.insert(name, shape.clone());
        }
        if prelude {
            self.prelude_types
                .insert(source_name(&id).to_owned(), id.clone());
        }
        self.data_params
            .insert(id.clone(), params.iter().map(|p| ord.contains(p)).collect());
        Ok(Data {
            grade,
            name: id,
            span: head.text_range(),
            params,
            ord,
            constructors,
        })
    }

    // Resolves the target of an `impl`, whose arguments are type variables that shadow the
    // prelude as a function's type parameters do.
    fn impl_target(&mut self, n: &Node) -> Result<Type> {
        let target = first(n)?;
        self.type_vars = target
            .children()
            .skip(1)
            .filter_map(|arg| name(arg).ok())
            .collect();
        self.node_ty(target)
    }

    fn methods(
        &mut self,
        n: &Node,
        target: Result<Type>,
        functions: &mut Vec<Function>,
    ) -> Result<()> {
        let owner = target?;
        let mut vars = Vec::new();
        let id = match &owner {
            Type::Name(id, _) => id,
            Type::Apply(id, _, args) => {
                for arg in args {
                    let Type::Name(var, _) = arg else {
                        return Err(unsupported(n));
                    };
                    if vars.contains(var)
                        || self.data_params.contains_key(var)
                        || Type::is_primitive(var)
                        || var == "Box"
                    {
                        return Err(unsupported(n));
                    }
                    vars.push(var.clone());
                }
                id
            }
            _ => return Err(unsupported(n)),
        };
        let Some(params) = self.data_params.get(id) else {
            return Err(unsupported(n));
        };
        if params.len() != vars.len() || n.children().any(|v| v.kind() == FOR_TYPE) {
            return Err(unsupported(n));
        }
        let bounds: Vec<_> = params
            .iter()
            .zip(&vars)
            .filter(|(ordered, _)| **ordered)
            .map(|(_, v)| v.clone())
            .collect();
        for method in n.children().skip(1) {
            let f = ast::FnDef::cast(member(&method)?).ok_or_else(|| unsupported(&method))?;
            let mut method = function(f, self, Some((&owner, &vars, id)))?;
            method.ord.extend_from_slice(&bounds);
            functions.push(method);
        }
        Ok(())
    }

    // Records each method's `T::f` path so a path can name a method declared later. A method and
    // a variant of the same enum cannot share a name, so `T::name` is never ambiguous.
    fn method_paths(&mut self, n: &Node, target: Option<&Type>) -> Result<()> {
        let Some(Type::Name(owner, _) | Type::Apply(owner, ..)) = target else {
            return Ok(());
        };
        for method in n.children().skip(1) {
            let Some(fname) = ast::FnDef::cast(member(&method)?).and_then(|f| f.name()) else {
                continue;
            };
            let variants = self.enums.get(owner);
            if variants.is_some_and(|vs| vs.iter().any(|v| source_name(v) == fname.text())) {
                let owner = source_name(owner);
                let message = format!("enum `{owner}` already has a variant `{fname}`");
                let kind = infer::ErrorKind::DuplicateConstructor;
                let help = format!("rename the method, since `{owner}::{fname}` names the variant");
                return Err(invalid_at(kind, fname.text_range(), message).help(help));
            }
            self.methods.insert(format!("{owner}::{fname}"));
        }
        Ok(())
    }

    /// Lowers a name or path that is not called.
    fn name_expr(&self, n: &Node) -> Result<ExprKind> {
        let p = path(n);
        Ok(match self.constructor(n, &p)? {
            Some(shape) => ExprKind::Make(shape, Vec::new()),
            // The head of a `T::f` path names a type, which may be the prelude's.
            None => ExprKind::Var(match p.split_once("::") {
                Some((owner, rest)) => format!("{}::{rest}", self.type_name(owner)),
                None => p,
            }),
        })
    }

    /// Returns the variant that the expression path `p` of atom `n` names, or `None` for a value
    /// or function.
    fn constructor(&self, n: &Node, p: &str) -> Result<Option<Shape>> {
        if p.contains("::") {
            return self.qualified_expr(n, p);
        }
        Ok(self.variant(p).cloned())
    }

    /// Resolves the expression path `T::name` to a variant of enum `T`. A method of `T` and a
    /// path whose head is a built-in type resolve to `None` and are left to the checker.
    fn qualified_expr(&self, n: &Node, p: &str) -> Result<Option<Shape>> {
        let Some((owner, item)) = split_qualified(p) else {
            return Ok(None);
        };
        let id = self.type_name(owner);
        if let Some(shape) = self.enum_variant(&id, item) {
            return Ok(Some(shape));
        }
        let builtin = Type::is_primitive(owner) || owner == "Box";
        if self.methods.contains(&format!("{id}::{item}"))
            || builtin && !self.data_params.contains_key(&id)
        {
            return Ok(None);
        }
        Err(self.no_variant(n, p, owner, item, &id, false))
    }

    /// Resolves the pattern path `T::name` to a variant of enum `T`.
    fn qualified_pattern(&self, n: &Node, p: &str) -> Result<Shape> {
        let (owner, item) = split_qualified(p).ok_or_else(|| unsupported(n))?;
        let id = self.type_name(owner);
        self.enum_variant(&id, item)
            .ok_or_else(|| self.no_variant(n, p, owner, item, &id, true))
    }

    fn enum_variant(&self, id: &str, item: &str) -> Option<Shape> {
        let variants = self.enums.get(id)?;
        let v = variants.iter().find(|v| source_name(v) == item)?;
        Some(Shape::Variant(v.clone()))
    }

    // Explains why `owner::item`, whose owner resolves to `id`, names no variant.
    fn no_variant(
        &self,
        n: &Node,
        p: &str,
        owner: &str,
        item: &str,
        id: &str,
        in_pattern: bool,
    ) -> Diagnostic {
        use infer::ErrorKind::*;
        // Variants are compared by name. Methods are compared by path, as the checker does, and
        // only expressions suggest one because a pattern cannot name a method.
        let prefix = format!("{id}::");
        let method = || {
            if in_pattern {
                return None;
            }
            let paths: Vec<_> = (self.methods.iter())
                .filter_map(|m| Some(format!("{owner}::{}", m.strip_prefix(&prefix)?)))
                .collect();
            infer::similar_name(p, paths.iter().map(String::as_str)).map(str::to_owned)
        };
        let did_you_mean = |path: String| format!("did you mean `{path}`?");
        let (kind, message, help) = if let Some(variants) = self.enums.get(id) {
            let variant = infer::similar_name(item, variants.iter().map(|v| source_name(v)));
            let help = variant
                .map(|v| format!("{owner}::{v}"))
                .or_else(method)
                .map(did_you_mean);
            (
                UnboundVariable,
                format!("enum `{owner}` has no variant `{item}`"),
                help,
            )
        } else if self.data_params.contains_key(id) {
            if in_pattern {
                let help = format!("match it with `{owner} {{ .. }}`");
                (
                    UnboundVariable,
                    format!("`{owner}` is a struct, not an enum"),
                    Some(help),
                )
            } else {
                let help = method().map_or_else(
                    || format!("construct it with `{owner} {{ .. }}`"),
                    did_you_mean,
                );
                (
                    UnknownMethod,
                    format!("struct `{owner}` has no function `{item}`"),
                    Some(help),
                )
            }
        } else if Type::is_primitive(owner) || owner == "Box" {
            (UnknownType, format!("`{owner}` is not an enum"), None)
        } else {
            let names = self.data_params.keys().map(|n| source_name(n));
            let help = infer::similar_name(owner, names).map(|n| did_you_mean(n.to_owned()));
            (UnknownType, format!("unknown type `{owner}`"), help)
        };
        let d = invalid(kind, n, message);
        match help {
            Some(help) => d.help(help),
            None => d,
        }
    }

    fn variant(&self, name: &str) -> Option<&Shape> {
        self.shapes.get(name).filter(|shape| {
            matches!(shape, Shape::Variant(_)) && !self.locals.iter().any(|local| local == name)
        })
    }

    fn pattern(&mut self, n: &Node) -> Result<Pattern> {
        let product = |cx: &mut Self, shape, skip| {
            Ok(Pattern::Product(
                shape,
                n.children()
                    .skip(skip)
                    .map(|p| cx.pattern(&p))
                    .collect::<Result<_>>()?,
                n.text_range(),
            ))
        };
        match n.kind() {
            GROUP => self.pattern(&first(n)?),
            UNIT => Ok(Pattern::Unit(n.text_range())),
            ARRAY => product(self, Shape::Array, 0),
            TUPLE => product(self, Shape::Tuple, 0),
            RECORD => {
                let (shape, arity, fields) = self.record_fields(n)?;
                // `..` discards the unlisted fields as if each were written `_`.
                let rest = n.children().find(|c| c.kind() == REST);
                let mut patterns: Vec<_> = (0..arity)
                    .map(|_| match &rest {
                        Some(rest) => Pattern::Discard(self.id(), rest.text_range()),
                        None => Pattern::Any(None),
                    })
                    .collect();
                for (i, field) in fields {
                    patterns[i] = match field.children().nth(1) {
                        Some(p) => self.pattern(&p)?,
                        None => Pattern::Any(Some(Bound(self.id(), name(first(&field)?)?))),
                    };
                }
                Ok(Pattern::Product(shape, patterns, n.text_range()))
            }
            APPLY => {
                let head = first(n)?;
                let p = path(&head);
                if p.contains("::") {
                    let shape = self.qualified_pattern(&head, &p)?;
                    return product(self, shape, 1);
                }
                let id = name(head)?;
                match self.shapes.get(&id).cloned() {
                    Some(shape @ Shape::Variant(_)) => product(self, shape, 1),
                    Some(_) => {
                        let message = format!("`{id}` is a struct, not an enum variant");
                        let d = invalid(infer::ErrorKind::UnboundVariable, n, message);
                        Err(d.help(format!("match it with `{id} {{ .. }}`")))
                    }
                    None => Err(invalid(
                        infer::ErrorKind::UnboundVariable,
                        n,
                        format!("unknown variant `{id}`"),
                    )),
                }
            }
            ATOM => {
                let token = n.first_token().ok_or_else(|| unsupported(n))?;
                match token.kind() {
                    UNDERSCORE => Ok(Pattern::Discard(self.id(), token.text_range())),
                    TRUE_KW | FALSE_KW => {
                        Ok(Pattern::Bool(token.kind() == TRUE_KW, n.text_range()))
                    }
                    INTEGER | MINUS => {
                        let token = n.last_token().ok_or_else(|| unsupported(n))?;
                        let ExprKind::Integer { value, suffix } =
                            integer(&token, n.first_token().is_some_and(|t| t.kind() == MINUS))?
                        else {
                            unreachable!()
                        };
                        Ok(Pattern::Integer(
                            value.ok_or_else(|| {
                                invalid(
                                    infer::ErrorKind::IntegerOutOfRange,
                                    n,
                                    "integer literal does not fit any integer type",
                                )
                            })?,
                            suffix,
                            n.text_range(),
                        ))
                    }
                    _ => {
                        let p = path(n);
                        if p.contains("::") {
                            let shape = self.qualified_pattern(n, &p)?;
                            return product(self, shape, 0);
                        }
                        let id = name(n.clone())?;
                        match self.shapes.get(&id) {
                            Some(shape @ Shape::Variant(_)) => product(self, shape.clone(), 0),
                            _ => Ok(Pattern::Any(Some(Bound(self.id(), id)))),
                        }
                    }
                }
            }
            _ => Err(unsupported(n)),
        }
    }

    // Returns the record shape, its field count, and each listed field with its index.
    fn record_fields(&self, n: &Node) -> Result<(Shape, usize, Listed)> {
        use infer::ErrorKind::*;
        let head = first(n)?;
        let id = path(&head);
        let (record_name, labels) = match self.shapes.get(&id).cloned() {
            Some(Shape::Record(record_name, labels)) => (record_name, labels),
            Some(_) => {
                let message = format!("`{id}` is an enum variant, not a struct");
                return Err(invalid(UnknownType, &head, message));
            }
            None => {
                return Err(invalid(
                    UnknownType,
                    &head,
                    format!("unknown struct `{id}`"),
                ))
            }
        };
        let mut args = Vec::new();
        let mut seen = vec![false; labels.len()];
        let mut base = false;
        for node in n.children().skip(1) {
            if matches!(node.kind(), BASE | REST) {
                base = true;
                continue;
            }
            let field = first(&node)?;
            let label = name(field.clone())?;
            let Some(i) = labels.iter().position(|n| n == &label) else {
                let message = format!("struct `{record_name}` has no field `{label}`");
                let mut d = invalid(UnknownField, &field, message);
                d.help = infer::similar_name(&label, labels.iter().map(String::as_str))
                    .map(|l| format!("did you mean `{l}`?").into());
                return Err(d);
            };
            if std::mem::replace(&mut seen[i], true) {
                let message = format!("duplicate field `{label}`");
                return Err(invalid(DuplicateField, &field, message));
            }
            args.push((i, node));
        }
        if !base && args.len() != labels.len() {
            let missing = labels
                .iter()
                .zip(&seen)
                .filter(|(_, seen)| !**seen)
                .map(|(l, _)| format!("`{l}`"))
                .collect::<Vec<_>>();
            let fields = if missing.len() == 1 {
                "field"
            } else {
                "fields"
            };
            let message = format!(
                "missing {fields} {} of struct `{record_name}`",
                missing.join(", ")
            );
            return Err(invalid(MissingField, n, message));
        }
        let arity = labels.len();
        Ok((Shape::Record(record_name, labels), arity, args))
    }

    fn record(&mut self, n: &Node) -> Result<ExprKind> {
        let (shape, _, fields) = self.record_fields(n)?;
        let args = fields
            .into_iter()
            .map(|(i, f)| Ok((i, node_expr(last(&f)?, self)?)))
            .collect::<Result<_>>()?;
        match n.children().find(|c| c.kind() == BASE) {
            Some(base) => self.update(shape, args, &base),
            None => Ok(ExprKind::Make(shape, args)),
        }
    }

    // Lowers `S { listed, ..base }` after the listed fields evaluate in source order. A place
    // base gives up only its unlisted fields, each projected as `base.field`. Any other base is
    // destructured with `_` for the listed fields, so it is evaluated once and the fields it
    // loses are released. The literal and `base` share one annotation, so the result has the
    // type of `base`, type arguments included.
    fn update(&mut self, shape: Shape, args: Vec<(usize, Expr)>, n: &Node) -> Result<ExprKind> {
        let Shape::Record(record, labels) = &shape else {
            unreachable!()
        };
        let span = n.text_range();
        let base = ungroup(first(n)?)?;
        let arity = self.records[record].0.len();
        let holes: Vec<_> = (0..arity).map(|_| Type::Hole(self.id())).collect();
        // `Apply` names the struct even where a type variable has the same name.
        let ty = Type::Apply(record.clone(), span, holes.clone());
        let missing: Vec<_> = (0..labels.len())
            .filter(|i| args.iter().all(|(j, _)| j != i))
            .collect();
        let place = self.is_place(&base);
        if place && !missing.is_empty() {
            let mut args = args;
            for i in missing {
                let value = node_expr(base.clone(), self)?;
                let value = self.expr(span, ExprKind::Ann(value.into(), ty.clone()));
                let field = ExprKind::Field(value.into(), labels[i].clone());
                args.push((i, self.expr(span, field)));
            }
            let make = self.expr(span, ExprKind::Make(shape, args));
            return Ok(ExprKind::Ann(make.into(), ty));
        }
        // Names that start with `%` cannot be written, so the temporaries shadow nothing. Each
        // listed value is checked against its field type before it is stored, as a literal
        // field would be.
        let hidden = |i: usize| format!("%{}", labels[i]);
        let mut stmts = Vec::new();
        let mut fields = Vec::new();
        for (i, value) in args {
            let value_span = value.span;
            let (params, field_types) = &self.records[record];
            let field_ty = instantiate(&field_types[i], params, &holes, &[]);
            let value = self.expr(value_span, ExprKind::Ann(value.into(), field_ty));
            stmts.push(Stmt::Bind(Bound(self.id(), hidden(i)), false, value));
            fields.push((i, self.expr(value_span, ExprKind::Var(hidden(i)))));
        }
        let value = node_expr(base, self)?;
        let value = self.expr(span, ExprKind::Ann(value.into(), ty.clone()));
        if place {
            let view = self.expr(span, ExprKind::Borrow(Mode::Shared, value.into()));
            stmts.push(Stmt::Expr(view));
        } else {
            let mut patterns = Vec::with_capacity(labels.len());
            for i in 0..labels.len() {
                let id = self.id();
                patterns.push(if missing.contains(&i) {
                    Pattern::Any(Some(Bound(id, hidden(i))))
                } else {
                    Pattern::Discard(id, span)
                });
            }
            for &i in &missing {
                fields.push((i, self.expr(span, ExprKind::Var(hidden(i)))));
            }
            let pattern = Pattern::Product(shape.clone(), patterns, span);
            stmts.push(Stmt::Destructure(pattern, span, value));
        }
        let make = self.expr(span, ExprKind::Make(shape, fields));
        let make = self.expr(span, ExprKind::Ann(make.into(), ty));
        Ok(ExprKind::Block(stmts, Some(make.into())))
    }

    // A local or `self` under field, `*`, and index projections whose indices are literals or
    // such places themselves, so projecting it once per field reads the same place again. A type
    // annotation around a place is that place.
    fn is_place(&self, n: &Node) -> bool {
        let Ok(n) = ungroup(n.clone()) else {
            return false;
        };
        let token = n.first_token().map(|t| t.kind());
        let base = || first(&n).is_ok_and(|b| self.is_place(&b));
        match n.kind() {
            ATOM if token == Some(SELF_KW) => true,
            ATOM => {
                token == Some(IDENT) && {
                    let p = path(&n);
                    self.variant(&p).is_none() && !p.contains("::")
                }
            }
            FIELD | ANNOTATION => base(),
            PREFIX => token == Some(STAR) && base(),
            INDEX => {
                let index = last(&n).and_then(ungroup);
                let literal = |i: &Node| {
                    i.kind() == ATOM && i.first_token().is_some_and(|t| t.kind() == INTEGER)
                };
                index.is_ok_and(|i| literal(&i) || self.is_place(&i)) && base()
            }
            _ => false,
        }
    }
}
