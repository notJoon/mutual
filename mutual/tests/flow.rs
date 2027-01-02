//! Step 5b-i: one forward pass checks initialization and loans together, so the first error in
//! program order is reported, and within one step initialization comes before conflicts.
use mutual::{check, DiagnosticKind::Ownership};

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
