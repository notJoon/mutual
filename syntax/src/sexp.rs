use crate::{SyntaxKind::*, SyntaxNode};

fn form(tag: &str, children: impl Iterator<Item = String>) -> String {
    let mut out = format!("({tag}");
    for child in children {
        out.push(' ');
        out.push_str(&child);
    }
    out.push(')');
    out
}

fn tokens(node: &SyntaxNode) -> impl Iterator<Item = crate::SyntaxToken> {
    node.children_with_tokens()
        .filter_map(rowan::NodeOrToken::into_token)
        .filter(|t| !t.kind().is_trivia())
}

/// Renders a syntax node as a test S-expression.
#[doc(hidden)]
pub fn sexp(node: &SyntaxNode) -> String {
    let mut children = node.children().map(|n| sexp(&n));
    let tag = match node.kind() {
        FILE => return children.collect::<Vec<_>>().join("\n"),
        ATOM => return tokens(node).map(|t| t.text().to_owned()).collect(),
        UNIT => return "()".into(),
        GROUP => return children.next().unwrap(),
        APPLY => return form(&children.next().unwrap(), children),
        PARAM_GROUP => {
            let mut names: Vec<_> = children.collect();
            let ty = names.pop().unwrap();
            return names
                .into_iter()
                .map(|n| format!("(: {n} {ty})"))
                .collect::<Vec<_>>()
                .join(" ");
        }
        BINARY | MODE | PREFIX => {
            let mut tokens = tokens(node);
            let token = tokens.next().unwrap();
            let modifier: String = tokens.map(|t| t.text().to_owned()).collect();
            if node.kind() == PREFIX && token.kind() == AMP_AMP {
                return format!("(& {})", form(&format!("&{modifier}"), children));
            }
            return form(&format!("{token}{modifier}"), children);
        }
        PUB_ITEM => "pub",
        IMPORT => "import",
        FN_DEF | FN_TYPE => "fn",
        IMPL => "impl",
        TRAIT => "trait",
        STRUCT => "struct",
        ENUM => "enum",
        FOR_TYPE | FOR => "for",
        GENERICS => "generics",
        PARAMS => "params",
        RET => "ret",
        FROM => "from",
        SLOT => "slot",
        USE => "use",
        WHERE => "where",
        CONSTRAINT | ANNOTATION => ":",
        TUPLE => "tuple",
        ARRAY_TYPE => "array-type",
        DYN_TYPE => "dyn",
        ARROW => "->",
        FORALL => "forall",
        BLOCK => "block",
        BIND => "bind",
        MUT_BIND => "mut-bind",
        MUT_DECL => "mut-decl",
        STORE => "store",
        RETURN => "return",
        BREAK => "break",
        CONTINUE => "continue",
        FIELD => ".",
        TRY => "?",
        INDEX => "index",
        CALL => "call",
        SPECIALIZE => "specialize",
        LAMBDA => "lambda",
        ARRAY => "array",
        REPEAT => "repeat",
        IF => "if",
        MATCH => "match",
        ARM => "arm",
        GUARD => "guard",
        WHILE => "while",
        LOOP => "loop",
        UNSAFE => "unsafe",
        ERROR => "error",
        _ => unreachable!("token kind in syntax node"),
    };
    form(tag, children)
}
