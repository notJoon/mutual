//! Helpers shared by the integration tests. Each test crate uses only some of them.
#![allow(dead_code)]

pub mod corpus;

use mutual::{check, eval, Diagnostic, ReplSession};

/// Why a program printed nothing to compare.
pub enum Stop {
    /// The checker rejected it with these diagnostics.
    Rejected(Vec<Diagnostic>),
    /// It failed while running.
    Failed(Diagnostic),
}

/// Checks `source` and runs its `main`, returning what it printed.
pub fn run(source: &str) -> Result<String, Stop> {
    let program = check(source).map_err(Stop::Rejected)?;
    let mut out = Vec::new();
    eval(&program, &mut out).map_err(Stop::Failed)?;
    Ok(String::from_utf8(out).unwrap())
}

/// Parses `source` as declarations if `declarations` holds and as statements otherwise, then
/// submits it to `session`. A parse error or the diagnostics of a rejection become debug text.
pub fn submit(
    session: &mut ReplSession,
    out: &mut Vec<u8>,
    source: &str,
    declarations: bool,
) -> Result<(), String> {
    let parse = if declarations {
        syntax::parse_file
    } else {
        syntax::parse_submission
    };
    let tree = parse(source).into_result().map_err(|e| format!("{e:?}"))?;
    session
        .submit(tree, out)
        .map(drop)
        .map_err(|r| format!("{:?}", r.diagnostics))
}
