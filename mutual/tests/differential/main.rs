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
        // Compare the offsets as well as the text: two reads of `u` have the same text.
        let text = e.span.map(|s| &src[s]);
        format!("{:?} at {:?} {text:?}: {}", e.kind, e.span, e.message)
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
    for seed in first..first + cases {
        let src = generate::Gen::new(seed).program();
        let Ok(program) = check(&src) else { continue };
        checked += 1;
        let expected = observe(&src, |out| reference::eval(&program, out));
        let actual = observe(&src, |out| eval(&program, out));
        failed_at_runtime += u64::from(expected.error.is_some());
        assert_eq!(
            actual, expected,
            "seed {seed} (replay with MUTUAL_DIFF_SEED={seed} MUTUAL_DIFF_CASES=1):\n{src}"
        );
    }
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
