use syntax::{
    parse_file, sexp, ErrorKind, Expected, LineIndex, ParseOutput, SyntaxKind, TextRange, TextSize,
};

fn range(start: usize, end: usize) -> TextRange {
    TextRange::new(start.try_into().unwrap(), end.try_into().unwrap())
}

fn parse(src: &str) -> ParseOutput {
    let parsed = parse_file(src);
    assert_eq!(parsed.syntax().to_string(), src);
    parsed
}

fn body(src: &str) -> String {
    format!("fn main() {{\n{src}\n}}")
}

fn check(src: &str, expected: &str) {
    assert_eq!(
        sexp(&parse(&body(src)).into_result().unwrap()),
        format!("(fn main (params) (block {}))", expected.replace('\n', " "))
    );
}

#[test]
fn precedence() {
    for (src, tree) in [
        ("x = a + b * c", "(bind x (+ a (* b c)))"),
        ("a - b - c", "(- (- a b) c)"),
        ("-a.b", "(- (. a b))"),
        ("*p.f", "(* (. p f))"),
        ("&mut x.y[i]", "(&mut (index (. x y) i))"),
        ("f(x)?.g", "(. (? (call f x)) g)"),
        ("x -> x + 1", "(lambda (params x) (+ x 1))"),
        ("(a & b) | c", "(| (& a b) c)"),
    ] {
        check(src, tree);
    }
}

#[test]
fn grammar_boundaries() {
    for (src, tree) in [
        ("*p.f := 1", "(store (* (. p f)) 1)"),
        ("x = a.. - b", "(bind x (.. a (- b)))"),
        ("for i in 0.. { f(i) }", "(for i (.. 0) (block (call f i)))"),
        ("f((a..), b)", "(call f (.. a) b)"),
        ("[a..]", "(array (.. a))"),
        ("x = a.. { b }", "(bind x (.. a (block b)))"),
        (
            "if f(a.. { b }) { c }",
            "(if (call f (.. a (block b))) (block c))",
        ),
        ("x = ()", "(bind x ())"),
        (
            "fn f(p: &&u8) {}",
            "(fn f (params (: p (& (& u8)))) (block))",
        ),
        ("f(&&x)", "(call f (& (& x)))"),
        ("a && b", "(&& a b)"),
        (
            "match x { -1 -> 0, _ -> 1 }",
            "(match x (arm -1 0) (arm _ 1))",
        ),
        (
            "match x { A -> p.f := 0, B -> break, C -> continue, D -> return, E -> return 1 }",
            "(match x (arm A (store (. p f) 0)) (arm B (break)) (arm C (continue)) (arm D (return)) (arm E (return 1)))",
        ),
        ("match x { A -> return\n B -> 1 }", "(match x (arm A (return)) (arm B 1))"),
        (
            "if let\nSome(x) = a {} else if let -1 = y {} else {}",
            "(if (let (Some x) a) (block) (if (let -1 y) (block) (block)))",
        ),
        ("while let (x, true) = f() {}", "(while (let (tuple x true) (call f)) (block))"),
        ("if let == x {}", "(if (== let x) (block))"),
        ("if let {}", "(if let (block))"),
        ("if let(a) == b {}", "(if (== (call let a) b) (block))"),
        ("if let[0] == 1 {}", "(if (== (index let 0) 1) (block))"),
        ("if let - 1 > 0 {}", "(if (> (- let 1) 0) (block))"),
    ] {
        if src.starts_with("fn ") {
            assert_eq!(sexp(&parse(src).into_result().unwrap()), tree);
        } else {
            check(src, tree);
        }
    }
    assert_eq!(
        parse("fn f()\n{ g() }").errors[0].kind,
        ErrorKind::TopLevelStatement
    );
    for (src, place) in [
        ("a + b := c", "a + b"),
        ("*f() := c", "*f()"),
        ("match x { A -> 1 := 2 }", "1"),
    ] {
        let src = body(src);
        let error = &parse(&src).errors[0];
        assert!(matches!(error.kind, ErrorKind::InvalidPlace { .. }));
        assert_eq!(&src[error.span], place);
    }
}

#[test]
fn operator_spans() {
    for (src, kind) in [
        (
            "a < b < c",
            ErrorKind::NonAssociative { op: SyntaxKind::LT },
        ),
        (
            "a & b | c",
            ErrorKind::MixedBitwise {
                first: SyntaxKind::AMP,
                second: SyntaxKind::PIPE,
            },
        ),
    ] {
        let src = body(src);
        let err = &parse(&src).errors[0];
        assert_eq!(err.kind, kind);
        let start = src.find("a ").unwrap();
        assert_eq!(err.span, range(start + 6, start + 7));
        assert_eq!(err.related, Some(range(start + 2, start + 3)));
    }
}

#[test]
fn delimiter_and_string_spans() {
    let src = "fn main() { f(\n x";
    let err = &parse(src).errors[0];
    assert_eq!(err.kind, ErrorKind::UnclosedDelimiter { open: '(' });
    assert_eq!(err.span, range(src.len(), src.len()));
    assert_eq!(err.related, Some(range(13, 14)));
    assert_eq!(LineIndex::new(src).line_col(err.span.start()), (2, 3));

    let err = &parse("\"abc").errors[0];
    assert_eq!(err.kind, ErrorKind::UnterminatedString);
    assert_eq!(err.span, range(0, 4));
}

#[test]
fn unicode_column_and_display() {
    let src = body("f(\"한글\", ) + )");
    let err = &parse(&src).errors[0];
    assert_eq!(LineIndex::new(&src).line_col(err.span.start()), (2, 13));
    assert_eq!(&src[err.span], ")");
    assert_eq!(err.to_string(), "unmatched `)`");
}

#[test]
fn asi() {
    check("a + // more\n b", "(+ a b)");
    check("f\n(x)", "f\nx");
    check("f(\n x\n + y\n)", "(call f (+ x y))");
}

#[test]
fn signature() {
    assert_eq!(sexp(&parse("fn f(x, y: u32) -> &T from x use(x: mut a) where T: Ord { }").into_result().unwrap()),
          "(fn f (params (: x u32) (: y u32)) (ret (& T)) (from x) (use (slot x (mut a))) (where (: T Ord)) (block))");
}

#[test]
fn arms_and_uninitialized_binding() {
    check(
        "match x { A(y) if y -> y, _ -> 0, }",
        "(match x (arm (A y) (guard y) y) (arm _ 0))",
    );
    check("mut x: T", "(mut-decl x T)");
}

#[test]
fn items_types_and_expressions() {
    parse("import a::b\npub trait Show<a> { fn show(self) }\nimpl Show<T> for T { fn show(self) {} }\ncopy enum E<a> { A, B(a, a) }\nstruct F { g: for<a, b> a -> b, h: dyn (mut A -> B), i: fn (once A -> B), buf: [u8; 8] }\nfn main() { f::<T>((x: T, y) -> T { x: x, y: y }, [1, 2])\nwhile true { break }; loop { continue }; unsafe { (1, false) } }").into_result().unwrap();
    // Thesis forms the checker does not accept yet still parse.
    parse("linear view struct Transfer { buf: &mut [u8] }\nfn start(buf: &mut [u8]) -> Transfer from buf\nfn fill(dst: &out u32) { *dst := 0 }\nimpl Lexer { fn peek(&self) -> &[u8] { &self.buf[self.pos..] } }\nfn bump(m: &Mutex<Counter>) -> Result<u32, Error> { with(m, c -> { check(c.n)?; Ok(c.n) }) }").into_result().unwrap();
}

#[test]
fn rejects_malformed_forms() {
    for src in [
        "fn f(x) {}",
        "dyn",
        "(x+y) -> x",
        "a+b := x",
        "fn f() -> once T",
        "fn f(x: dyn (T))",
        "a b",
        "match x { A -> 1 B -> 2 }",
    ] {
        let input = if src.starts_with("fn ") {
            src.to_owned()
        } else {
            body(src)
        };
        assert!(parse(&input).into_result().is_err(), "{src}");
    }
}

#[test]
fn trivia_ranges() {
    let src = "fn f() { a // c\n b }";
    let root = parse(src).into_result().unwrap();
    for (kind, text) in [(SyntaxKind::COMMENT, "// c"), (SyntaxKind::NEWLINE, "\n")] {
        let token = root
            .descendants_with_tokens()
            .filter_map(rowan::NodeOrToken::into_token)
            .find(|t| t.kind() == kind)
            .unwrap();
        let start = src.find(text).unwrap();
        assert_eq!(usize::from(token.text_range().start()), start);
        assert_eq!(usize::from(token.text_range().end()), start + text.len());
    }
    parse("\t// 한글  \n\nfn f() {\t}  \n")
        .into_result()
        .unwrap();
}

#[test]
fn recover_binding() {
    for src in [
        "fn f() { x = ; y = 1 }",
        "fn f() { x = (1; y = 1 }",
        "fn f() { g(, { x; z }); y = 1 }",
        "fn f() { a < b < c\ny = 1 }",
    ] {
        let parsed = parse(src);
        assert_eq!(parsed.errors.len(), 1);
        let root = parsed.syntax();
        let mut nodes = root.descendants();
        assert!(nodes.any(|n| n.kind() == SyntaxKind::ERROR));
        assert!(nodes.any(|n| n.kind() == SyntaxKind::BIND && sexp(&n) == "(bind y 1)"));
    }
}

#[test]
fn recover_item() {
    for src in ["fn f() { a < b < c }\nfn g() { }", "fn f(\nfn g() { }"] {
        let parsed = parse(src);
        assert_eq!(parsed.errors.len(), 1);
        if src.starts_with("fn f(\n") {
            assert_eq!(
                parsed.errors[0].kind,
                ErrorKind::UnclosedDelimiter { open: '(' }
            );
        }
        assert!(parsed
            .syntax()
            .children()
            .any(|n| n.kind() == SyntaxKind::FN_DEF && sexp(&n) == "(fn g (params) (block))"));
    }
}

#[test]
fn invalid_characters_do_not_stop_lexing() {
    let parsed = parse("☃\nfn g() { @; y = 1 }");
    assert_eq!(parsed.errors.len(), 2);
    assert!(parsed
        .errors
        .iter()
        .all(|e| e.kind == ErrorKind::InvalidToken));
    assert!(parsed
        .syntax()
        .descendants()
        .any(|n| n.kind() == SyntaxKind::BIND));
}

#[test]
fn recover_match_arm_inside_its_function() {
    for (bad_arm, expected_arms) in [
        ("A -> 1;", 2),
        ("A -> 1", 2),
        ("A -> ,", 1),
        ("A -> g(, x),", 1),
    ] {
        let src = body(&format!("match x {{ {bad_arm} B -> 2 }}\ny = 1"));
        let parsed = parse(&src);
        assert_eq!(parsed.errors.len(), 1, "{bad_arm}: {:?}", parsed.errors);
        let root = parsed.syntax();
        let function = root
            .children()
            .find(|n| n.kind() == SyntaxKind::FN_DEF)
            .unwrap();
        let block = function
            .children()
            .find(|n| n.kind() == SyntaxKind::BLOCK)
            .unwrap();
        let mut stmts = block.children();
        let arms = stmts.next().unwrap();
        assert_eq!(arms.kind(), SyntaxKind::MATCH);
        let arms: Vec<_> = arms
            .children()
            .filter(|n| n.kind() == SyntaxKind::ARM)
            .collect();
        assert_eq!(arms.len(), expected_arms);
        assert_eq!(sexp(arms.last().unwrap()), "(arm B 2)");
        assert_eq!(sexp(&stmts.next().unwrap()), "(bind y 1)");
    }
}

#[test]
fn keyword_in_argument_preserves_enclosing_function() {
    for src in ["g(fn); y = 1", "g(\nfn); y = 1"] {
        let parsed = parse(&body(src));
        assert_eq!(parsed.errors.len(), 1);
        assert_eq!(
            parsed.errors[0].kind,
            ErrorKind::Unexpected {
                expected: vec![Expected::Expression],
                found: SyntaxKind::FN_KW
            }
        );
        assert_eq!(
            sexp(&parsed.syntax()),
            "(fn main (params) (block (error g) (bind y 1)))"
        );
    }
}

/// A bad type in a binding annotation gets the same error as in the `mut` form, rather than one
/// about the `:` before it.
#[test]
fn binding_annotations_report_their_type_errors() {
    for ty in [
        "forall a. a -> a",
        "S<_>",
        "[u8; n]",
        "(u8, bool",
        "Box<>",
        "mut u8",
        "for<a> ",
        "u8 ->",
    ] {
        let plain = &parse(&body(&format!("x: {ty} = e"))).errors[0];
        let mutable = &parse(&body(&format!("mut x: {ty} = e"))).errors[0];
        assert_eq!(
            (
                plain.to_string(),
                plain.help(),
                plain.span + TextSize::from(4)
            ),
            (mutable.to_string(), mutable.help(), mutable.span),
            "{ty}"
        );
    }
}

#[test]
fn comparison_after_generic_close() {
    check("g::<T>==x", "(== (specialize g T) x)");
    check("g::<F<G<T>>>==x", "(== (specialize g (F (G T))) x)");
    check("g::<T>>=x", "(>= (specialize g T) x)");
    check("a>=b", "(>= a b)");
    check("x: Box<u8>= e", "(bind x (Box u8) e)");
    check("x: F<G<u8>>= e", "(bind x (F (G u8)) e)");
}

#[test]
fn diagnostic_guidance() {
    for (src, help, related) in [
        ("fn f()\n{}", Some("move `{` onto the `fn` line"), None),
        (
            "fn f() { 1 := 2 }",
            Some("`:=` needs a variable, field, index, or `*` place"),
            None,
        ),
        (
            "fn f() { 1 += 2 }",
            Some("`+=` needs a variable, field, index, or `*` place"),
            None,
        ),
        (
            "fn f() { 1 <<= 2 }",
            Some("`<<=` needs a variable, field, index, or `*` place"),
            None,
        ),
        (
            "fn f() { a < b < c }",
            Some("use parentheses to group the operators"),
            Some("previous operator here"),
        ),
        (
            "fn f() { a & b | c }",
            Some("use parentheses to group the operators"),
            Some("previous operator here"),
        ),
        (
            "fn f() { match x { A -> mut y = 1 } }",
            Some("wrap the arm body in `{ }`"),
            None,
        ),
        (
            "fn f() { match x { A -> x = 1 } }",
            Some("assign with `:=`, or wrap a binding in `{ }`"),
            None,
        ),
        (
            "fn f() { if let P = a && b {} }",
            Some("`if let` cannot be combined with `&&` or `||`; nest an `if`"),
            None,
        ),
        ("fn f(", None, Some("opened here")),
    ] {
        let error = &parse(src).errors[0];
        assert_eq!((error.help(), error.related_label()), (help, related));
    }
}

#[test]
fn unicode_line_index() {
    let index = syntax::LineIndex::new("가a\n나\n");
    for (byte, location) in [(0u32, (1, 1)), (3, (1, 2)), (8, (2, 2)), (9, (3, 1))] {
        assert_eq!(index.line_col(byte.into()), location);
    }
}

#[test]
fn typed_operator_tokens() {
    use SyntaxKind::*;
    let parsed = parse("fn f() { a << 2 +% 3 }");
    let root = parsed.into_result().unwrap();
    let tokens: Vec<_> = root
        .descendants_with_tokens()
        .filter_map(rowan::NodeOrToken::into_token)
        .filter(|t| !t.kind().is_trivia())
        .map(|t| t.kind())
        .collect();
    assert_eq!(
        tokens,
        [
            FN_KW,
            IDENT,
            L_PAREN,
            R_PAREN,
            L_BRACE,
            IDENT,
            LT_LT,
            INTEGER,
            PLUS_PERCENT,
            INTEGER,
            R_BRACE
        ]
    );
}

#[test]
fn excessive_nesting_reports_an_error() {
    let n = 8192;
    for body in [
        format!("{}0{}", "(".repeat(n), ")".repeat(n)),
        format!("{}0", "x -> ".repeat(n)),
        format!("(0 : {}u8)", "u8 -> ".repeat(n)),
        format!("(0 : {}u8)", "for<a> ".repeat(n)),
        format!("f{}", "(true)".repeat(n)),
    ] {
        let src = format!("fn f() {{ {body} }}");
        assert!(parse(&src)
            .errors
            .iter()
            .any(|e| e.kind == ErrorKind::NestingLimit));
    }
}

#[test]
fn annotations_share_the_expression_nesting_limit() {
    let wrap = |s: &str| format!("{}{s}{}", "(".repeat(36), ")".repeat(36));
    for body in [wrap("1"), format!("(1 : {})", wrap("u8"))] {
        let src = format!("fn f() {{ {body} }}");
        assert!(parse(&src).errors.is_empty());
    }
    let src = format!("fn f() {{ {} }}", wrap(&format!("(1 : {})", wrap("u8"))));
    assert!(parse(&src)
        .errors
        .iter()
        .any(|e| e.kind == ErrorKind::NestingLimit));
}

#[test]
fn calls_include_the_callee_in_the_nesting_limit() {
    let calls = "(true)".repeat(36);
    let src = format!("fn f() {{ f{calls} }}");
    assert!(parse(&src).errors.is_empty());
    let src = format!("fn f() {{ (f{calls}){calls} }}");
    assert!(parse(&src)
        .errors
        .iter()
        .any(|e| e.kind == ErrorKind::NestingLimit));
}

#[test]
fn nesting_diagnostic_covers_the_flattened_subtree() {
    let src = format!("fn f() {{ f{} }}", "  ()".repeat(60));
    let parsed = parse(&src);
    let [diagnostic] = parsed.errors.as_slice() else {
        panic!("expected one nesting diagnostic");
    };
    assert_eq!(diagnostic.kind, ErrorKind::NestingLimit);
    let subtree = parsed
        .syntax()
        .descendants()
        .find(|n| n.kind() == SyntaxKind::ERROR)
        .unwrap();
    assert_eq!(diagnostic.span, subtree.text_range());
    assert!(subtree.text().to_string().contains('f'));
}

#[test]
fn quantified_function_wrappers() {
    for ty in ["fn(for<a> a -> a)", "dyn(for<a> a -> a)"] {
        parse(&format!("fn f(p: {ty}) {{}}")).into_result().unwrap();
    }
}

#[test]
fn record_literals_in_control_flow_heads() {
    check(
        "if p == (P { x: 1 }) {}",
        "(if (== p (record P (: x 1))) (block))",
    );
    check("while p {}", "(while p (block))");
    check("for i in p {}", "(for i p (block))");
    check("match p { _ -> () }", "(match p (arm _ ()))");
    for src in ["if p == P { x: 1 } {}", "f(x: 1)"] {
        assert!(parse(&body(src)).into_result().is_err(), "{src}");
    }
}

#[test]
fn file_and_submission_share_item_parsing_and_recovery() {
    for src in ["// comment\nfn f() { true }", "fn f() { (1 }\nfn g() {}"] {
        let file = parse_file(src);
        let submission = syntax::parse_submission(src);
        assert_eq!(file.green(), submission.green());
        assert_eq!(file.errors, submission.errors);
    }

    let src = "x = 1u8\nx";
    assert_eq!(parse_file(src).errors[0].kind, ErrorKind::TopLevelStatement);
    let statements = syntax::parse_submission(src).into_result().unwrap();
    assert_eq!(statements.kind(), SyntaxKind::BLOCK);
    assert_eq!(statements.to_string(), src);
}
