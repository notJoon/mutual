use crate::{SyntaxKind, SyntaxKind::*, SyntaxNode, SyntaxToken};

macro_rules! view {
    ($( $name:ident => $doc:literal ),+ $(,)?) => {$(
        #[doc = $doc]
        #[derive(Debug, Clone)]
        pub struct $name(SyntaxNode);
    )+};
}

view! {
    SourceFile => "Views the items in a source file.",
    FnDef => "Views a function declaration.",
    ParamGroup => "Views names sharing a parameter type.",
    Atom => "Views a literal or name.",
    Block => "Views the statements in a block.",
    BinExpr => "Views a binary operator and its operands.",
    PrefixExpr => "Views a prefix operator and its operand.",
    Group => "Views a parenthesized expression or type.",
    Annotation => "Views an expression with a type annotation.",
    Arm => "Views a match arm.",
    Let => "Views a pattern condition.",
    IfExpr => "Views a condition and its branches.",
    WhileExpr => "Views a conditional loop.",
    LoopExpr => "Views an unconditional loop.",
    ReturnExpr => "Views an optional return value.",
    Call => "Views a callee and its arguments.",
    Lambda => "Views a lambda's parameters and body.",
    Param => "Views a lambda parameter and optional annotation.",
    Binding => "Views a binding pattern and initializer.",
    Declaration => "Views a mutable declaration.",
    Store => "Views an assignment.",
    Arrow => "Views a function type's domain and codomain.",
    Forall => "Views a quantified type.",
    Tuple => "Views the elements of a tuple type.",
}

fn child(node: &SyntaxNode, kind: SyntaxKind) -> Option<SyntaxNode> {
    node.children().find(|n| n.kind() == kind)
}

fn tokens(node: &SyntaxNode) -> impl Iterator<Item = SyntaxToken> {
    node.children_with_tokens()
        .filter_map(rowan::NodeOrToken::into_token)
        .filter(|t| !t.kind().is_trivia())
}

/// Identifies an item in a source file.
#[derive(Debug, Clone)]
pub enum Item {
    /// A function declaration.
    Fn(FnDef),
    /// An item without a specialized view.
    Other(SyntaxNode),
}

impl SourceFile {
    /// Wraps a file root.
    pub fn cast(node: SyntaxNode) -> Option<Self> {
        (node.kind() == FILE).then_some(Self(node))
    }

    /// Iterates over top-level items in source order.
    pub fn items(&self) -> impl Iterator<Item = Item> {
        self.0.children().map(|node| {
            let node = if node.kind() == PUB_ITEM {
                node.first_child().unwrap_or(node)
            } else {
                node
            };
            match node.kind() {
                FN_DEF => Item::Fn(FnDef(node)),
                _ => Item::Other(node),
            }
        })
    }
}

impl FnDef {
    /// Wraps a function or inherent method declaration.
    pub fn cast(node: SyntaxNode) -> Option<Self> {
        (node.kind() == FN_DEF).then_some(Self(node))
    }

    /// Returns the underlying declaration node.
    pub fn syntax(&self) -> &SyntaxNode {
        &self.0
    }

    /// Returns whether the declaration is marked `pub`.
    pub fn is_public(&self) -> bool {
        self.0.parent().is_some_and(|p| p.kind() == PUB_ITEM)
    }

    /// Returns the declared name.
    pub fn name(&self) -> Option<SyntaxToken> {
        Atom(child(&self.0, ATOM)?).name()
    }

    /// Iterates over generic parameter declarations.
    pub fn generics(&self) -> impl Iterator<Item = SyntaxNode> {
        child(&self.0, GENERICS)
            .into_iter()
            .flat_map(|n| n.children())
    }

    /// Iterates over parameter groups, returning the original node for receiver parameters.
    pub fn params(&self) -> impl Iterator<Item = Result<ParamGroup, SyntaxNode>> {
        child(&self.0, PARAMS)
            .into_iter()
            .flat_map(|n| n.children())
            .map(|n| match n.kind() {
                PARAM_GROUP => Ok(ParamGroup(n)),
                _ => Err(n),
            })
    }

    /// Returns the explicit return type.
    pub fn ret_type(&self) -> Option<Type> {
        Type::cast(child(&self.0, RET)?.first_child()?)
    }

    /// Returns the function body.
    pub fn body(&self) -> Option<Block> {
        child(&self.0, BLOCK).map(Block)
    }

    /// Iterates over from, use, and where clauses.
    pub fn clauses(&self) -> impl Iterator<Item = SyntaxNode> {
        self.0
            .children()
            .filter(|n| matches!(n.kind(), FROM | USE | WHERE))
    }
}

impl Atom {
    /// Wraps an atomic syntax node.
    pub fn cast(node: SyntaxNode) -> Option<Self> {
        (node.kind() == ATOM).then_some(Self(node))
    }

    /// Returns the first non-trivia token.
    pub fn token(&self) -> Option<SyntaxToken> {
        tokens(&self.0).next()
    }

    /// Returns a single unqualified identifier.
    pub fn name(&self) -> Option<SyntaxToken> {
        let mut tokens = tokens(&self.0);
        let token = tokens.next()?;
        (token.kind() == IDENT && tokens.next().is_none()).then_some(token)
    }
}

impl Block {
    /// Returns the underlying block node.
    pub fn syntax(&self) -> &SyntaxNode {
        &self.0
    }

    /// Iterates over statements, including the trailing expression.
    pub fn statements(&self) -> impl Iterator<Item = Statement> {
        self.0.children().map(Statement::from)
    }

    /// Returns whether a semicolon terminates the final statement.
    pub fn has_trailing_semicolon(&self) -> bool {
        self.0
            .children_with_tokens()
            .filter(|e| !e.kind().is_trivia() && e.kind() != R_BRACE)
            .last()
            .is_some_and(|e| e.kind() == SEMI)
    }
}

/// Distinguishes declarations and assignments from expression statements.
#[derive(Debug, Clone)]
pub enum Statement {
    /// Binds a pattern to a value.
    Bind(Binding),
    /// Declares a mutable name with a type.
    Declare(Declaration),
    /// Assigns a value to a place.
    Store(Store),
    /// Evaluates an expression.
    Expr(Expr),
}

impl From<SyntaxNode> for Statement {
    fn from(n: SyntaxNode) -> Self {
        match n.kind() {
            BIND | MUT_BIND => Statement::Bind(Binding(n)),
            MUT_DECL => Statement::Declare(Declaration(n)),
            STORE => Statement::Store(Store(n)),
            _ => Statement::Expr(Expr::cast(n.clone()).unwrap_or(Expr::Other(n))),
        }
    }
}

impl Arm {
    /// Wraps a match arm.
    pub fn cast(node: SyntaxNode) -> Option<Self> {
        (node.kind() == ARM).then_some(Self(node))
    }

    /// Returns the pattern node.
    pub fn pattern(&self) -> Option<SyntaxNode> {
        self.0.first_child()
    }

    /// Returns the guard expression.
    pub fn guard(&self) -> Option<Expr> {
        Expr::cast(child(&self.0, GUARD)?.first_child()?)
    }

    /// Returns the arm body.
    pub fn body(&self) -> Option<Statement> {
        self.0
            .children()
            .skip(1)
            .find(|n| n.kind() != GUARD)
            .map(Statement::from)
    }
}

impl Let {
    /// Returns the underlying condition node.
    pub fn syntax(&self) -> &SyntaxNode {
        &self.0
    }

    /// Returns the pattern node.
    pub fn pattern(&self) -> Option<SyntaxNode> {
        self.0.first_child()
    }

    /// Returns the expression tested against the pattern.
    pub fn value(&self) -> Option<Expr> {
        Expr::cast(self.0.children().nth(1)?)
    }
}

macro_rules! syntax_enum {
    ($name:ident, $doc:literal,
     nodes { $( $kind:ident => $view:ident($wrapper:ident) ),+ }
     leaves { $( $leaf:ident => $variant:ident ),+ }
     other { $( $other:ident ),+ }) => {
        #[doc = $doc]
        #[derive(Debug, Clone)]
        pub enum $name {
            $(#[doc = concat!("Views the `", stringify!($kind), "` form.")]
              $view($wrapper),)+
            $(#[doc = concat!("Views the `", stringify!($leaf), "` form.")]
              $variant(SyntaxNode),)+
            /// Preserves a form without specialized accessors.
            Other(SyntaxNode),
        }

        impl $name {
            /// Wraps a node of the corresponding grammatical category.
            pub fn cast(node: SyntaxNode) -> Option<Self> {
                Some(match node.kind() {
                    $($kind => Self::$view($wrapper(node)),)+
                    $($leaf => Self::$variant(node),)+
                    $($other)|+ => Self::Other(node),
                    _ => return None,
                })
            }

            /// Returns the underlying syntax node.
            pub fn syntax(&self) -> &SyntaxNode {
                match self {
                    $(Self::$view(view) => &view.0,)+
                    $(Self::$variant(node))|+ | Self::Other(node) => node,
                }
            }
        }
    }
}

syntax_enum!(Expr, "Views a Mutual expression.",
    nodes { ATOM => Atom(Atom), GROUP => Group(Group), ANNOTATION => Annotation(Annotation),
        BLOCK => Block(Block), IF => If(IfExpr), WHILE => While(WhileExpr), LOOP => Loop(LoopExpr),
        RETURN => Return(ReturnExpr), BINARY => Binary(BinExpr), PREFIX => Prefix(PrefixExpr),
        CALL => Call(Call), LAMBDA => Lambda(Lambda) }
    leaves { UNIT => Unit, BREAK => Break, CONTINUE => Continue }
    other { FIELD, TRY, INDEX, SPECIALIZE, ARRAY, REPEAT, MATCH, FOR, UNSAFE, TUPLE, RECORD, ERROR });

syntax_enum!(Type, "Views a Mutual type.",
    nodes { ATOM => Name(Atom), GROUP => Group(Group), TUPLE => Tuple(Tuple),
        ARROW => Arrow(Arrow), FORALL => Forall(Forall) }
    leaves { UNIT => Unit }
    other { PREFIX, APPLY, ARRAY_TYPE, FN_TYPE, DYN_TYPE, MODE, ERROR });

impl Tuple {
    /// Iterates over the tuple's element types.
    pub fn elements(&self) -> impl Iterator<Item = Type> {
        self.0.children().filter_map(Type::cast)
    }
}

impl Binding {
    /// Returns whether the binding is mutable.
    pub fn is_mutable(&self) -> bool {
        self.0.kind() == MUT_BIND
    }

    /// Returns the pattern node.
    pub fn pattern(&self) -> Option<SyntaxNode> {
        self.0.first_child()
    }

    /// Returns the annotated type in `x: T = e`.
    pub fn ty(&self) -> Option<Type> {
        let mut children = self.0.children();
        let ty = children.nth(1)?;
        children.next()?;
        Type::cast(ty)
    }

    /// Returns the value node.
    pub fn value(&self) -> Option<Expr> {
        Expr::cast(self.0.last_child()?)
    }
}

impl Call {
    /// Iterates over call arguments in source order.
    pub fn args(&self) -> impl Iterator<Item = Expr> {
        self.0.children().skip(1).filter_map(Expr::cast)
    }

    /// Returns the callee node.
    pub fn callee(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }
}

impl Lambda {
    /// Iterates over lambda parameters in source order.
    pub fn params(&self) -> impl Iterator<Item = Param> {
        child(&self.0, PARAMS)
            .into_iter()
            .flat_map(|n| n.children())
            .map(Param)
    }

    /// Returns the body node.
    pub fn body(&self) -> Option<Expr> {
        Expr::cast(self.0.children().nth(1)?)
    }
}

impl Param {
    /// Returns the parameter's name node.
    pub fn name(&self) -> Option<SyntaxNode> {
        if self.0.kind() == CONSTRAINT {
            return self.0.first_child();
        }
        Some(self.0.clone())
    }

    /// Returns the declared type.
    pub fn ty(&self) -> Option<Type> {
        Type::cast(self.0.children().nth(1)?)
    }
}

impl ParamGroup {
    /// Returns the declared type.
    pub fn ty(&self) -> Option<Type> {
        Type::cast(self.0.last_child()?)
    }

    /// Iterates over the declared names.
    pub fn names(&self) -> impl Iterator<Item = SyntaxNode> {
        let last = self.0.last_child();
        self.0
            .children()
            .take_while(move |n| Some(n) != last.as_ref())
    }
}

impl BinExpr {
    /// Returns the left operand.
    pub fn lhs(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }

    /// Returns the right operand when present.
    pub fn rhs(&self) -> Option<Expr> {
        Expr::cast(self.0.children().nth(1)?)
    }

    /// Returns the operator kind.
    pub fn op(&self) -> Option<SyntaxKind> {
        tokens(&self.0).next().map(|t| t.kind())
    }
}

impl PrefixExpr {
    /// Returns the operand node.
    pub fn operand(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }

    /// Returns the operator kind.
    pub fn op(&self) -> Option<SyntaxKind> {
        tokens(&self.0).next().map(|t| t.kind())
    }
}

impl Group {
    /// Returns the parenthesized expression.
    pub fn expr(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }

    /// Returns the parenthesized type.
    pub fn ty(&self) -> Option<Type> {
        Type::cast(self.0.first_child()?)
    }
}

impl Annotation {
    /// Returns the value node.
    pub fn value(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }

    /// Returns the declared type.
    pub fn ty(&self) -> Option<Type> {
        Type::cast(self.0.children().nth(1)?)
    }
}

impl IfExpr {
    /// Returns the pattern condition, when present.
    pub fn test(&self) -> Option<Let> {
        self.0.first_child().filter(|n| n.kind() == LET).map(Let)
    }

    /// Returns the condition node.
    pub fn condition(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }

    /// Returns the then branch node.
    pub fn then_branch(&self) -> Option<Expr> {
        Expr::cast(self.0.children().nth(1)?)
    }

    /// Returns the else branch node.
    pub fn else_branch(&self) -> Option<Expr> {
        Expr::cast(self.0.children().nth(2)?)
    }
}

impl WhileExpr {
    /// Returns the pattern condition, when present.
    pub fn test(&self) -> Option<Let> {
        self.0.first_child().filter(|n| n.kind() == LET).map(Let)
    }

    /// Returns the condition node.
    pub fn condition(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }

    /// Returns the body node.
    pub fn body(&self) -> Option<Expr> {
        Expr::cast(self.0.children().nth(1)?)
    }
}

impl LoopExpr {
    /// Returns the body node.
    pub fn body(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }
}

impl ReturnExpr {
    /// Returns the value node.
    pub fn value(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }
}

impl Declaration {
    /// Returns the name node.
    pub fn name(&self) -> Option<SyntaxNode> {
        self.0.first_child()
    }

    /// Returns the declared type.
    pub fn ty(&self) -> Option<Type> {
        Type::cast(self.0.children().nth(1)?)
    }
}

impl Store {
    /// Returns the underlying assignment node.
    pub fn syntax(&self) -> &SyntaxNode {
        &self.0
    }

    /// Returns the place node.
    pub fn place(&self) -> Option<Expr> {
        Expr::cast(self.0.first_child()?)
    }

    /// Returns the operator of a compound assignment such as `+=`, or `None` for a plain `:=`.
    pub fn compound_op(&self) -> Option<SyntaxKind> {
        tokens(&self.0)
            .map(|t| t.kind())
            .find(|&kind| kind != COLON_EQ)
    }

    /// Returns the value node.
    pub fn value(&self) -> Option<Expr> {
        Expr::cast(self.0.children().nth(1)?)
    }
}

impl Arrow {
    /// Returns the domain node.
    pub fn domain(&self) -> Option<Type> {
        Type::cast(self.0.first_child()?)
    }

    /// Returns the codomain node.
    pub fn codomain(&self) -> Option<Type> {
        Type::cast(self.0.children().nth(1)?)
    }
}

impl Forall {
    /// Returns the body node.
    pub fn body(&self) -> Option<Type> {
        Type::cast(self.0.last_child()?)
    }

    /// Iterates over the binders, each a name or a name with a bound.
    pub fn binders(&self) -> impl Iterator<Item = SyntaxNode> {
        child(&self.0, GENERICS)
            .into_iter()
            .flat_map(|n| n.children())
    }
}
