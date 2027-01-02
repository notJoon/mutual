//! Differential test: the bytecode VM must print and report exactly what the original tree
//! walker does on thousands of generated programs.
//!
//! This is the check that caught the bytecode compiler reporting `(u : i32)` instead of `u` for
//! an uninitialized read. Raise `MUTUAL_DIFF_CASES` to search longer, and set
//! `MUTUAL_DIFF_SEED` to replay a reported failure.
mod generate;
mod reference;

use mutual::{check, eval, Diagnostic};

/// Captures everything a user can observe from a run.
#[derive(Debug, PartialEq)]
struct Outcome {
    output: String,
    error: Option<String>,
}

fn observe(src: &str, run: impl FnOnce(&mut Vec<u8>) -> Result<(), Diagnostic>) -> Outcome {
    let mut out = Vec::new();
    let error = run(&mut out).err().map(|e| {
        assert_ne!(
            e.kind,
            mutual::DiagnosticKind::Runtime(mutual::RuntimeKind::Uninitialized),
            "{src}"
        );
        // Compare the offsets as well as the text: two reads of `u` have the same text. The
        // message is left out because the VM adds operand values that the reference omits.
        let text = e.span.map(|s| &src[s]);
        format!("{:?} at {:?} {text:?}", e.kind, e.span)
    });
    Outcome {
        output: String::from_utf8(out).unwrap(),
        error,
    }
}

fn env(name: &str, default: u64) -> u64 {
    std::env::var(name).map_or(default, |v| v.parse().expect("a number"))
}

#[test]
fn vm_matches_reference_evaluator() {
    let cases = env("MUTUAL_DIFF_CASES", 2000);
    let first = env("MUTUAL_DIFF_SEED", 0);
    let (mut checked, mut failed_at_runtime) = (0, 0);
    let mut ownership_errors = 0;
    for seed in first..first + cases {
        let src = generate::Gen::new(seed).program();
        let program = match check(&src) {
            Ok(program) => program,
            Err(errors) => {
                ownership_errors += usize::from(
                    errors
                        .iter()
                        .any(|e| e.kind == mutual::DiagnosticKind::Ownership),
                );
                continue;
            }
        };
        checked += 1;
        let expected = observe(&src, |out| reference::eval(&program, out));
        let actual = observe(&src, |out| eval(&program, out));
        failed_at_runtime += u64::from(expected.error.is_some());
        assert_eq!(
            actual, expected,
            "seed {seed} (replay with MUTUAL_DIFF_SEED={seed} MUTUAL_DIFF_CASES=1):\n{src}"
        );
    }
    eprintln!("{checked} executed, {failed_at_runtime} runtime errors, {ownership_errors} rejected by ownership");
    // Guard against the generator drifting into programs that never type check or never fail.
    if cases >= 500 {
        assert!(
            checked * 3 > cases,
            "only {checked} of {cases} programs type checked"
        );
        assert!(
            failed_at_runtime * 10 > checked,
            "only {failed_at_runtime} runtime errors"
        );
    }
}

fn assert_execution(src: &str, expected_output: &str, error: Option<(mutual::RuntimeKind, &str)>) {
    let program = check(src).unwrap();
    for run in [eval, reference::eval] {
        let mut output = Vec::new();
        let result = run(&program, &mut output);
        assert_eq!(output, expected_output.as_bytes(), "{src}");
        let expected = error.map(|(kind, text)| {
            let start = src.find(text).unwrap() as u32;
            (
                mutual::DiagnosticKind::Runtime(kind),
                Some(syntax::TextRange::new(
                    start.into(),
                    (start + text.len() as u32).into(),
                )),
            )
        });
        assert_eq!(result.err().map(|e| (e.kind, e.span)), expected, "{src}");
    }
}

#[test]
fn explicit_panic() {
    for (src, call) in [
        ("fn main() -> bool { loop { panic(); break } }", "panic()"),
        ("fn main() { f = panic; f(); print(true) }", "f()"),
    ] {
        assert_execution(src, "", Some((mutual::RuntimeKind::Panic, call)));
    }
}

#[test]
fn integer_boundaries() {
    use mutual::RuntimeKind::{DivisionByZero, InvalidShift, Overflow};
    for (expr, expected) in [
        ("0u8 -| 1u8", Ok("0\n")),
        ("1i8 << 7", Ok("-128\n")),
        ("1i8 / 0", Err(DivisionByZero)),
        ("-128i8 / -1i8", Err(Overflow)),
        ("65535u16 +% 1", Ok("0\n")),
        ("32767i16 +| 1", Ok("32767\n")),
        ("1u32 << 32", Err(InvalidShift)),
        ("-2147483648i32 >> 31", Ok("-1\n")),
        ("18446744073709551615u64 +% 1", Ok("0\n")),
        (
            "18446744073709551615u64 *% 18446744073709551615u64",
            Ok("1\n"),
        ),
        ("9223372036854775807i64 + 1", Err(Overflow)),
        ("0usize - 1", Err(Overflow)),
        ("1isize << -1", Err(InvalidShift)),
    ] {
        let src = format!("fn main() {{ print({expr}) }}");
        match expected {
            Ok(output) => assert_execution(&src, output, None),
            Err(kind) => assert_execution(&src, "", Some((kind, expr))),
        }
    }
}

#[test]
fn call_depth_boundary_includes_main() {
    use mutual::eval::MAX_CALL_DEPTH;
    for (n, error) in [
        (MAX_CALL_DEPTH - 2, None),
        (
            MAX_CALL_DEPTH - 1,
            Some((mutual::RuntimeKind::StackOverflow, "rec(n - 1)")),
        ),
    ] {
        let src =
            format!("fn rec(n: i32) {{ if n > 0 {{ rec(n - 1) }} }}\nfn main() {{ rec({n}i32) }}");
        assert_execution(&src, "", error);
    }
}

#[test]
fn data_examples_agree_with_goldens() {
    for (src, expected) in [
        (
            include_str!("../../../examples/tree.mt"),
            include_str!("../../../examples/tree.out"),
        ),
        (
            include_str!("../../../examples/state.mt"),
            include_str!("../../../examples/state.out"),
        ),
        (
            include_str!("../../../examples/point.mt"),
            include_str!("../../../examples/point.out"),
        ),
    ] {
        assert_execution(src, expected, None);
    }
}

#[test]
fn generic_methods_preserve_copies_and_constructor_evaluation_order() {
    assert_execution(
        "copy struct Pair<a> { x: a, y: a }
         impl Pair<t> {
           fn new(x,y: t) -> Pair<t> { Pair { x: x, y: y } }
           fn first(self) -> t { self.x }
         }
         fn main() {
           mut i = 1u8
           mut p = Pair { y: { i := i + 1; (i,i) }, x: { i := i + 1; (i,i) } }
           q = p
           p.x.0 := q.y.1
           print(p)
           print(q)
           print(Pair::new(true,false).first())
         }",
        "Pair { x: (2, 3), y: (2, 2) }\nPair { x: (3, 3), y: (2, 2) }\ntrue\n",
        None,
    );
}

#[test]
fn nested_patterns_guard_fallthrough_and_capture() {
    assert_execution(
        "enum E { A, B((i8,bool)) }
         fn f(x: E) -> () -> i8 {
           match x {
             B((-1,b)) if b -> () -> 0
             B((n,_)) -> () -> n
             A -> () -> 7
           }
         }
         fn main() { print(f(B((-1,false)))()); print(f(B((-1,true)))()); print(f(A)()) }",
        "-1\n0\n7\n",
        None,
    );
}
