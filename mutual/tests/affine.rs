use mutual::{check, eval, DiagnosticKind};
use std::{fs, path::Path};

#[test]
fn affine_cases() {
    cases("affine");
}

#[test]
fn linear_cases() {
    cases("linear");
}

fn cases(directory: &str) {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join(directory);
    let mut cases: Vec<_> = fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "mt"))
        .collect();
    assert!(!cases.is_empty());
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
            failures.push(format!("{name}: {message}"));
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}
