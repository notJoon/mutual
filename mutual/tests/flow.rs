//! Step 5b-i: one forward pass checks initialization and loans together, so the first failing
//! point in program order is reported. Within one step the operands are checked in order, and at
//! each place initialization comes before conflicts. A closure reports its capture conflicts
//! before its body, and a view the body never uses where the closure is checked.
use mutual::{check, DiagnosticKind::Ownership, ReplSession};

fn first(src: &str) -> String {
    let errors = check(src).unwrap_err();
    let d = &errors[0];
    assert_eq!(d.kind, Ownership, "{errors:?}");
    let line = src[..usize::from(d.span.unwrap().start())].lines().count();
    format!("{line}: {}", d.message)
}

fn expect(cases: &[(&str, &str)]) {
    for (src, want) in cases {
        assert_eq!(first(src), *want, "{src}");
    }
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
    fn session(first: &str, second: &str) -> mutual::Diagnostic {
        let mut repl = ReplSession::default();
        let mut out = Vec::new();
        let mut submit = |src| {
            repl.submit(
                syntax::parse_submission(src).into_result().unwrap(),
                &mut out,
            )
        };
        submit(first).unwrap();
        let rejected = submit(second).unwrap_err();
        let d = rejected.diagnostics.into_iter().next().unwrap();
        assert_eq!(d.kind, Ownership);
        d
    }

    let d = session("mut x = 1u8; r = &x; while false {}", "x := 2; print(*r)");
    assert_eq!(d.message, "cannot write `x` while it is borrowed");
    let d = session(
        "mut x = box(1u8); while false { x := box(2u8); y = x; print(unbox(y)) }",
        "print(unbox(x))",
    );
    assert_eq!(d.message, "use of possibly moved value `x`");
    assert_eq!(d.notes[0].1, "value moved here");
}

#[test]
fn operands_in_order_within_one_step() {
    expect(&[
        (
            include_str!("flow/order-conflict-then-move-bad.mt"),
            "7: cannot read `x` while it is borrowed",
        ),
        (
            include_str!("flow/order-conflict-then-move-split-bad.mt"),
            "7: cannot read `x` while it is borrowed",
        ),
        (
            include_str!("flow/order-move-then-conflict-bad.mt"),
            "9: use of moved value `n`",
        ),
    ]);
}

#[test]
fn initialization_before_conflict_at_each_place() {
    expect(&[
        (
            include_str!("flow/order-uninit-then-conflict-bad.mt"),
            "8: use of `n` before it is assigned",
        ),
        (
            include_str!("flow/order-partial-move-then-conflict-bad.mt"),
            "8: use of partially moved value `x`",
        ),
        (
            include_str!("flow/order-capture-conflict-then-uninit-bad.mt"),
            "6: cannot read `x` while it is borrowed",
        ),
    ]);
}

#[test]
fn call_entry_before_footprint_conflicts() {
    expect(&[
        (
            include_str!("flow/order-entry-then-conflict-bad.mt"),
            "21: value moved out of `t.0.a` is not put back before this use",
        ),
        (
            include_str!("flow/order-entry-hole-then-conflict-bad.mt"),
            "19: value moved out of `t.0.a` is not put back before this use",
        ),
    ]);
}

#[test]
fn closure_capture_before_its_body() {
    expect(&[(
        include_str!("flow/order-capture-then-body-bad.mt"),
        "5: cannot read `x` while it is borrowed",
    )]);
}

#[test]
fn closure_must_use_in_program_order() {
    expect(&[
        (
            include_str!("flow/order-closure-unused-then-move-bad.mt"),
            "3: view `r` is never used",
        ),
        (
            include_str!("flow/order-closure-unused-then-conflict-bad.mt"),
            "3: view `s` is never used",
        ),
    ]);
}

#[test]
fn first_visit_before_path_and_fixpoint_errors() {
    expect(&[
        (
            include_str!("flow/order-exit-move-then-hole-bad.mt"),
            "5: use of moved value `b`",
        ),
        (
            include_str!("flow/order-loop-move-then-carried-loan-bad.mt"),
            "10: use of moved value `b`",
        ),
    ]);
}

#[test]
fn linear_drop_before_scope_loan() {
    expect(&[(
        include_str!("flow/order-linear-drop-then-scope-loan-bad.mt"),
        "8: linear value `t` is dropped without being consumed",
    )]);
}

#[test]
fn call_entry_sees_a_move_carried_around_the_loop() {
    let src = include_str!("flow/loop-entry-moved-bad.mt");
    assert_eq!(first(src), "10: use of moved value `p.a`");
    let d = &check(src).unwrap_err()[0];
    assert_eq!(
        d.notes[0].1,
        "value moved here in a previous iteration of the loop"
    );
}
