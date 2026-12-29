use infer::{hir::ExprKind, InferredType, IntTy};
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
    let related = error.related.unwrap().0;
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
    assert_eq!(&err.source[d.related.unwrap().0], "Tx { id: 8 }");
    submit("Tx { id } = t").unwrap();
    submit("t = true").unwrap();
    submit("print(id)").unwrap();
    assert_eq!(out, b"8\n");
}
