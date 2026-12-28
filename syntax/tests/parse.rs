use syntax::{parse_file, sexp, ErrorKind, Parse, Span, SyntaxKind};

fn parse(src: &str) -> Parse {
    let parsed = parse_file(src);
    assert_eq!(parsed.syntax().to_string(), src);
    parsed
}

fn body(src: &str) -> String {
    format!("fn main() {{\n{src}\n}}")
}

fn check(src: &str, expected: &str) {
    assert_eq!(
        sexp(&parse(&body(src)).ok().unwrap()),
        format!("(fn main (params) (block {}))", expected.replace('\n', " "))
    );
}

macro_rules! example {
    ($name:ident, $n:literal) => {
        #[test]
        fn $name() {
            let chunk = include_str!("examples.mt")
                .split("// example ")
                .nth($n)
                .unwrap();
            let (number, src) = chunk.split_once('\n').unwrap();
            assert_eq!(number, stringify!($n));
            parse(src).ok().unwrap();
        }
    };
}
example!(example_1, 1);
example!(example_2, 2);
example!(example_3, 3);
example!(example_4, 4);
example!(example_5, 5);
example!(example_6, 6);
example!(example_7, 7);
example!(example_8, 8);
example!(example_9, 9);
example!(example_10, 10);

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
        ("f(&&x)", "(call f (& (& x)))"),
        ("a && b", "(&& a b)"),
        (
            "match x { -1 -> 0, _ -> 1 }",
            "(match x (arm -1 0) (arm _ 1))",
        ),
    ] {
        check(src, tree);
    }
    assert_eq!(
        parse("fn f()\n{ g() }").errors[0].kind,
        ErrorKind::TopLevelStatement
    );
    for src in ["a + b := c", "*f() := c"] {
        assert_eq!(parse(&body(src)).errors[0].kind, ErrorKind::InvalidPlace);
    }
}

#[test]
fn operator_spans() {
    for (src, kind) in [
        ("a < b < c", ErrorKind::NonAssociative { op: "<".into() }),
        (
            "a & b | c",
            ErrorKind::MixedBitwise {
                first: "&".into(),
                second: "|".into(),
            },
        ),
    ] {
        let src = body(src);
        let err = &parse(&src).errors[0];
        assert_eq!(err.kind, kind);
        let start = src.find("a ").unwrap();
        assert_eq!(
            err.span,
            Span {
                start: start + 6,
                end: start + 7
            }
        );
        assert_eq!(
            err.related,
            Some(Span {
                start: start + 2,
                end: start + 3
            })
        );
    }
}

#[test]
fn delimiter_and_string_spans() {
    let src = "fn main() { f(\n x";
    let err = &parse(src).errors[0];
    assert_eq!(err.kind, ErrorKind::UnclosedDelimiter { open: '(' });
    assert_eq!(
        err.span,
        Span {
            start: src.len(),
            end: src.len()
        }
    );
    assert_eq!(err.related, Some(Span { start: 13, end: 14 }));
    assert_eq!(err.line_col(src), (2, 3));

    let err = &parse("\"abc").errors[0];
    assert_eq!(err.kind, ErrorKind::UnterminatedString);
    assert_eq!(err.span, Span { start: 0, end: 4 });
}

#[test]
fn unicode_column_and_display() {
    let src = body("f(\"한글\", ) + )");
    let err = &parse(&src).errors[0];
    assert_eq!(err.line_col(&src), (2, 13));
    assert_eq!(&src[err.span.start..err.span.end], ")");
    assert_eq!(err.to_string(), "expected expression, found \")\"");
}

#[test]
fn asi() {
    check("a + // more\n b", "(+ a b)");
    check("f\n(x)", "f\nx");
    check("f(\n x\n + y\n)", "(call f (+ x y))");
}

#[test]
fn signature() {
    assert_eq!(sexp(&parse("fn f(x, y: u32) -> &T from x use(x: mut a) where T: Ord { }").ok().unwrap()),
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
    parse("import a::b\npub trait Show<a> { fn show(self) }\nimpl Show<T> for T { fn show(self) {} }\ncopy enum E<a> { A, B(a, a) }\nstruct F { g: forall a b. a -> b, h: dyn (mut A -> B), i: fn (once A -> B), buf: [u8; 8] }\nfn main() { f::<T>((x: T, y) -> T(x: x, y: y), [1, 2])\nwhile true { break }; loop { continue }; unsafe { (1, false) } }").ok().unwrap();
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
        "1foo",
        "a b",
        "match x { A -> 1 B -> 2 }",
    ] {
        let input = if src.starts_with("fn ") {
            src.to_owned()
        } else {
            body(src)
        };
        assert!(parse(&input).ok().is_err(), "{src}");
    }
}

#[test]
fn trivia_ranges() {
    let src = "fn f() { a // c\n b }";
    let root = parse(src).ok().unwrap();
    for (kind, text) in [(SyntaxKind::COMMENT, "// c"), (SyntaxKind::NEWLINE, "\n")] {
        let token = root
            .descendants_with_tokens()
            .filter_map(|e| e.into_token())
            .find(|t| t.kind() == kind)
            .unwrap();
        let start = src.find(text).unwrap();
        assert_eq!(usize::from(token.text_range().start()), start);
        assert_eq!(usize::from(token.text_range().end()), start + text.len());
    }
    parse("\t// 한글  \n\nfn f() {\t}  \n").ok().unwrap();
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
                expected: vec!["expression"],
                found: "fn".into()
            }
        );
        assert_eq!(
            sexp(&parsed.syntax()),
            "(fn main (params) (block (error g) (bind y 1)))"
        );
    }
}

#[test]
fn comparison_after_generic_close() {
    check("g::<T>==x", "(== (specialize g T) x)");
    check("g::<F<G<T>>>==x", "(== (specialize g (F (G T))) x)");
    check("g::<T>>=x", "(>= (specialize g T) x)");
    check("a>=b", "(>= a b)");
}
