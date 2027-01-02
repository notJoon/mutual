//! Step 5b-i: one forward pass checks initialization and loans together, so the first error in
//! program order is reported, and within one step initialization comes before conflicts.
use mutual::{check, DiagnosticKind::Ownership, ReplSession};

fn first(src: &str) -> String {
    let errors = check(src).unwrap_err();
    let d = &errors[0];
    assert_eq!(d.kind, Ownership, "{errors:?}");
    let line = src[..usize::from(d.span.unwrap().start())].lines().count();
    format!("{line}: {}", d.message)
}

#[test]
fn priority_move_before_conflict() {
    let got = first(include_str!("flow/priority-move-bad.mt"));
    assert_eq!(got, "7: use of moved value `s`");
}

#[test]
fn priority_root_before_derived() {
    let got = first(include_str!("flow/priority-root-bad.mt"));
    assert_eq!(got, "7: use of moved value `x`");
}

#[test]
fn repl_forgets_loop_markers_at_the_end_of_a_submission() {
    let mut repl = ReplSession::default();
    let mut out = Vec::new();
    let mut submit = |src| {
        repl.submit(
            syntax::parse_submission(src).into_result().unwrap(),
            &mut out,
        )
    };
    submit("mut x = 1u8; r = &x; while false {}").unwrap();
    let rejected = submit("x := 2; print(*r)").unwrap_err();
    let d = &rejected.diagnostics[0];
    assert_eq!(d.kind, Ownership);
    assert_eq!(d.message, "cannot write `x` while it is borrowed");
}
