use mutual::{check, eval, DiagnosticKind};
use std::{fs, path::Path};

/// Runs every `tests/<dir>/*.mt` case. Directories are discovered, so a new one cannot be missed.
#[test]
fn ownership_cases() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests");
    let mut dirs: Vec<_> = fs::read_dir(root)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.is_dir() && has_cases(path))
        .collect();
    dirs.sort();
    assert!(!dirs.is_empty());
    let failures: Vec<_> = dirs.iter().flat_map(|dir| cases(dir)).collect();
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}

fn has_cases(dir: &Path) -> bool {
    fs::read_dir(dir).unwrap().any(|entry| {
        entry
            .unwrap()
            .path()
            .extension()
            .is_some_and(|ext| ext == "mt")
    })
}

fn cases(dir: &Path) -> Vec<String> {
    let directory = dir.file_name().unwrap().to_str().unwrap();
    let mut cases: Vec<_> = fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "mt"))
        .collect();
    cases.sort();
    let mut failures = Vec::new();
    for path in cases {
        let name = path.file_name().unwrap().to_str().unwrap();
        let source = fs::read_to_string(&path).unwrap();
        let failure = if name.ends_with("-ok.mt") {
            let mut output = Vec::new();
            match check(&source) {
                Ok(program) => eval(&program, &mut output)
                    .err()
                    .map(|e| format!("{e:?}, output = {:?}", String::from_utf8_lossy(&output))),
                Err(errors) => Some(format!("{errors:?}")),
            }
        } else {
            assert!(name.ends_with("-bad.mt"), "{name}");
            match check(&source) {
                Err(errors)
                    if !errors.is_empty()
                        && errors.iter().all(|d| {
                            matches!(d.kind, DiagnosticKind::Ownership | DiagnosticKind::Type(_))
                        }) =>
                {
                    None
                }
                Err(errors) => Some(format!("{errors:?}")),
                Ok(_) => Some("check succeeded".into()),
            }
        };
        if let Some(message) = failure {
            failures.push(format!("{directory}/{name}: {message}"));
        }
    }
    failures
}

/// Guard violations keep their own message whichever mechanism detects them.
#[test]
fn guard_cases_name_the_guard() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/guard");
    for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        let name = path.file_name().unwrap().to_str().unwrap().to_string();
        if !name.ends_with("-bad.mt") {
            continue;
        }
        let errors = check(&fs::read_to_string(&path).unwrap()).unwrap_err();
        assert!(
            errors[0]
                .message
                .contains("cannot move or modify the match subject in a guard"),
            "{name}: {errors:?}"
        );
    }
}
