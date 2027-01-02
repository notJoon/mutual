mod common;

use infer::{
    hir::{ExprKind, Name},
    InferredType, IntTy,
};
use mutual::{check, eval_submission, DiagnosticKind, EntryKind};

#[test]
fn literal_type_by_expression_id() {
    let program = check("fn f() -> u16 { 42 }").unwrap();
    let ExprKind::Block(_, Some(tail)) = &program.module().functions[0].body.kind else {
        panic!("expected a tail")
    };
    assert_eq!(
        program.type_at(tail.id),
        Some(&InferredType::Integer(IntTy::U16))
    );
    assert_eq!(program.literal(tail.id).unwrap().value(), 42);
}

#[test]
fn prelude_declarations_keep_their_source_names() {
    let program =
        check("impl Option<a> { fn f(self) -> u8 { 1 } }\nfn g() -> Option<u8> { Some(1u8) }")
            .unwrap();
    assert_eq!(
        program.signature("Option::f"),
        Some("for<a> Option<a> -> u8")
    );
    let g = program
        .module()
        .functions
        .iter()
        .find(|f| f.name == "g")
        .unwrap();
    let ExprKind::Block(_, Some(tail)) = &g.body.kind else {
        panic!("expected a tail")
    };
    let Some(InferredType::Named(name, _)) = program.type_at(tail.id) else {
        panic!("expected a nominal type")
    };
    assert_eq!(name, &Name::prelude("Option"));
}

#[test]
fn submission_errors_index_the_returned_user_source() {
    let declarations = "// 한글\nfn f() {}";
    let mutual::Rejected {
        source,
        diagnostics: errors,
    } = eval_submission(declarations, "1u8 < 2u8 < 3u8", &mut Vec::new()).unwrap_err();
    assert_eq!(source, format!("{declarations}\n1u8 < 2u8 < 3u8"));
    let error = &errors[0];
    assert!(matches!(
        error.kind,
        DiagnosticKind::Syntax(syntax::ErrorKind::NonAssociative { .. })
    ));
    let primary = error.span.unwrap();
    let related = error.notes[0].0;
    assert_eq!(usize::from(primary.start()), source.rfind('<').unwrap());
    assert_eq!(usize::from(related.start()), source.find('<').unwrap());
    assert_eq!(&source[primary], "<");
}

#[test]
fn submission_return_is_a_typed_error_before_execution() {
    let mut out = Vec::new();
    let mutual::Rejected {
        source,
        diagnostics: errors,
    } = eval_submission("", "print(true); return", &mut out).unwrap_err();
    assert_eq!(
        errors[0].kind,
        DiagnosticKind::Entry(EntryKind::ReturnOutsideLambda)
    );
    assert_eq!(&source[errors[0].span.unwrap()], "return");
    assert!(out.is_empty());
    assert!(eval_submission(
        "fn f() { return }",
        "g = () -> { return }; f(); g()",
        &mut out
    )
    .is_ok());
}

#[test]
fn repl_accepts_a_boolean_chain_within_the_submission_nesting_limit() {
    let source = ["true"; 61].join(" && ");
    assert!(syntax::parse_submission(&source).errors.is_empty());
    let mut out = Vec::new();
    assert!(eval_submission("", &source, &mut out).unwrap());
    assert_eq!(out, b"true\n");
}

#[test]
fn submission_rejects_a_declaration_in_statements() {
    let rejected = eval_submission("", "fn f() {}", &mut Vec::new()).unwrap_err();
    assert!(matches!(
        rejected.diagnostics[0].kind,
        DiagnosticKind::Syntax(_)
    ));
}

#[test]
fn repl_keeps_a_linear_binding_until_consumed() {
    let mut repl = mutual::ReplSession::default();
    let mut out = Vec::new();
    let mut submit = |src| {
        repl.submit(
            syntax::parse_submission(src).into_result().unwrap(),
            &mut out,
        )
    };
    submit("linear struct Tx { id: u32 }").unwrap();
    submit("discard = x -> ()").unwrap();
    assert!(submit("discard(Tx { id: 1 })").is_err());
    submit("t = Tx { id: 8 }").unwrap();
    let err = submit("print(false); t = true").unwrap_err();
    let d = &err.diagnostics[0];
    assert_eq!(d.kind, DiagnosticKind::Ownership);
    assert_eq!(&err.source[d.notes[0].0], "Tx { id: 8 }");
    submit("Tx { id } = t").unwrap();
    submit("t = true").unwrap();
    submit("print(id)").unwrap();
    assert_eq!(out, b"8\n");
}

#[test]
fn repl_rejects_shadowing_a_linear_value_within_a_pattern() {
    let mut repl = mutual::ReplSession::default();
    let mut out = Vec::new();
    let mut submit = |src| {
        repl.submit(
            syntax::parse_submission(src).into_result().unwrap(),
            &mut out,
        )
    };
    submit("linear struct Tx { id: u32 }").unwrap();
    submit("a = [Tx { id: 1 }, Tx { id: 2 }]").unwrap();
    for src in ["[x, x] = a", "(x, x) = (a, true)"] {
        let err = submit(src).unwrap_err();
        assert_eq!(err.diagnostics[0].kind, DiagnosticKind::Ownership);
    }
    submit("[Tx { id: first }, Tx { id: second }] = a").unwrap();
    submit("print(first); print(second)").unwrap();
    assert_eq!(out, b"1\n2\n");
}

fn session() -> (mutual::ReplSession, Vec<u8>) {
    (mutual::ReplSession::default(), Vec::new())
}

fn submit(repl: &mut mutual::ReplSession, out: &mut Vec<u8>, src: &str) -> bool {
    common::submit(repl, out, src, false).is_ok()
}

#[test]
fn repl_owner_access_invalidates_a_saved_exclusive_view() {
    let (mut repl, mut out) = session();
    assert!(submit(&mut repl, &mut out, "mut n = 1u8"));
    assert!(submit(&mut repl, &mut out, "r = &mut n"));
    assert!(submit(&mut repl, &mut out, "print(n)"));
    assert!(!submit(&mut repl, &mut out, "print(*r)"));
    assert!(submit(&mut repl, &mut out, "n := 2"));
    assert!(submit(&mut repl, &mut out, "print(n)"));
    assert_eq!(out, b"1\n2\n");
}

#[test]
fn repl_saved_view_still_conflicts_within_one_submission() {
    let (mut repl, mut out) = session();
    assert!(submit(&mut repl, &mut out, "mut n = 1u8"));
    assert!(!submit(
        &mut repl,
        &mut out,
        "r = &mut n\nprint(n)\n*r := 2"
    ));
    assert!(submit(&mut repl, &mut out, "r = &mut n\n*r := 2\nprint(n)"));
    assert_eq!(out, b"2\n");
}

#[test]
fn repl_reading_through_a_shared_view_keeps_it() {
    let (mut repl, mut out) = session();
    assert!(submit(&mut repl, &mut out, "mut n = 1u8"));
    assert!(submit(&mut repl, &mut out, "s = &n"));
    assert!(submit(&mut repl, &mut out, "print(n)"));
    assert!(submit(&mut repl, &mut out, "print(*s)"));
    assert!(submit(&mut repl, &mut out, "n := 2"));
    assert!(!submit(&mut repl, &mut out, "print(*s)"));
    assert_eq!(out, b"1\n1\n");
}

#[test]
fn repl_resolves_a_loop_source_within_one_submission() {
    let mut repl = mutual::ReplSession::default();
    let mut out = Vec::new();
    let mut submit = |src| {
        repl.submit(
            syntax::parse_submission(src).into_result().unwrap(),
            &mut out,
        )
    };
    let err = submit("f = a -> { for x in a { print(x) } }").unwrap_err();
    assert_eq!(
        err.diagnostics[0].kind,
        DiagnosticKind::Type(infer::ErrorKind::NotIterable)
    );
    submit("g = a -> { for x in a { print(x) } }; g([1u8, 2])").unwrap();
    assert_eq!(out, b"1\n2\n");
}

#[test]
fn repl_unsolved_types_cannot_acquire_views() {
    for (definition, call) in [
        (
            "escape = f -> { x = (1u8, 2u8); f(&x) }",
            "dangling = escape(r -> r); print((*dangling).0 + 1u8)",
        ),
        (
            "f = (i, s, v) -> { mut l = i; w = if true { s } else { &mut l }; *w := v }",
            "a = 1u8; mut dst = (&a,); f((&a,), &mut dst, (&a,))",
        ),
    ] {
        let (mut repl, mut out) = session();
        repl.submit(
            syntax::parse_submission(definition).into_result().unwrap(),
            &mut out,
        )
        .unwrap();
        let err = repl
            .submit(
                syntax::parse_submission(call).into_result().unwrap(),
                &mut out,
            )
            .unwrap_err();
        assert_eq!(
            err.diagnostics[0].kind,
            DiagnosticKind::Type(infer::ErrorKind::InvalidView)
        );
        assert!(out.is_empty());
    }
}

#[test]
fn repl_shadowed_saved_slots_cannot_retain_local_views() {
    let (mut repl, mut out) = session();
    assert!(submit(
        &mut repl,
        &mut out,
        "a = 1u8; mut t = ((&a,), (&a,)); u = &t.0"
    ));
    let src = "{ y = 2u8; t.1 := (&y,) }; t = true";
    let err = repl
        .submit(
            syntax::parse_submission(src).into_result().unwrap(),
            &mut out,
        )
        .unwrap_err();
    assert_eq!(err.diagnostics[0].kind, DiagnosticKind::Ownership);
    assert_eq!(err.diagnostics[0].message, "returns a view of local `y`");
    assert!(submit(&mut repl, &mut out, "print(u)"));
    assert_eq!(out, b"(1,)\n");
}

#[test]
fn repl_keeps_returned_view_summaries_of_accepted_declarations() {
    let (mut repl, mut out) = session();
    assert!(submit(&mut repl, &mut out, "struct D { a: u8, b: u8 }"));
    assert!(submit(&mut repl, &mut out, "fn fa(d: &D) -> &u8 { &d.a }"));
    assert!(!submit(
        &mut repl,
        &mut out,
        "fn fb(d: &D) -> &u8 { &d.b }
         fn bad() -> u8 { mut x = 1u8; r = &x; x := 2; *r }"
    ));
    assert!(submit(&mut repl, &mut out, "fn g(d: &D) -> &u8 { fa(d) }"));
    assert!(submit(&mut repl, &mut out, "mut d = D { a: 1, b: 2 }"));
    assert!(submit(
        &mut repl,
        &mut out,
        "t = g(&d); d.b := 5; print(*t)"
    ));
    assert!(!submit(
        &mut repl,
        &mut out,
        "u = g(&d); d.a := 5; print(*u)"
    ));
    assert_eq!(out, b"1\n");
}

#[test]
fn repl_solves_recursive_summaries_and_keeps_them_after_a_failed_group() {
    let (mut repl, mut out) = session();
    assert!(submit(
        &mut repl,
        &mut out,
        "struct D { a: u8, b: u8, c: u8 }"
    ));
    assert!(submit(
        &mut repl,
        &mut out,
        "fn f(d: &D, k: u8) -> &u8 { if k == 0 { &d.a } else { g(d, k - 1) } }
         fn g(d: &D, k: u8) -> &u8 { if k == 0 { &d.b } else { f(d, k - 1) } }"
    ));
    // A rejected group that calls an accepted function leaves its summary intact.
    assert!(!submit(
        &mut repl,
        &mut out,
        "fn h(d: &D) -> &u8 { f(d, 1) }
         fn bad() -> u8 { mut x = 1u8; r = &x; x := 2; *r }"
    ));
    assert!(submit(
        &mut repl,
        &mut out,
        "mut d = D { a: 1, b: 2, c: 3 }"
    ));
    assert!(submit(
        &mut repl,
        &mut out,
        "t = f(&d, 1); d.c := 5; print(*t)"
    ));
    assert!(!submit(
        &mut repl,
        &mut out,
        "u = f(&d, 1); d.b := 5; print(*u)"
    ));
    assert_eq!(out, b"2\n");
}

#[test]
fn repl_calls_invalidate_saved_views_only_within_the_footprint() {
    let (mut repl, mut out) = session();
    assert!(submit(
        &mut repl,
        &mut out,
        "struct L { a: u8, b: u8 }
         fn set_a(l: &mut L) { l.a := 9 }
         fn set_b(l: &mut L) { l.b := 7 }"
    ));
    assert!(submit(
        &mut repl,
        &mut out,
        "mut lx = L { a: 1, b: 2 }; wb = &lx.b"
    ));
    assert!(submit(&mut repl, &mut out, "set_a(&mut lx); print(*wb)"));
    assert!(submit(&mut repl, &mut out, "set_b(&mut lx)"));
    assert!(!submit(&mut repl, &mut out, "print(*wb)"));
    assert_eq!(out, b"2\n");
}
