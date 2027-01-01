//! Guards that run every `.mt` file in the repository, and mutations of each that declare
//! colliding names, through the checker in file and REPL `:load` modes.
use mutual::{check, DiagnosticKind, ReplSession};
use std::{cell::Cell, fs, panic, path::Path, sync::Once};
use syntax::{SyntaxKind::*, TextRange};

/// Every `.mt` file under `examples/` and `mutual/tests/`, with its path.
fn sources() -> Vec<(String, String)> {
    fn walk(root: &Path, dir: &Path, out: &mut Vec<(String, String)>) {
        let mut entries: Vec<_> = fs::read_dir(dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .collect();
        entries.sort();
        for path in entries {
            if path.is_dir() {
                walk(root, &path, out);
            } else if path.extension().is_some_and(|e| e == "mt") {
                let source = fs::read_to_string(&path).unwrap();
                let label = path.strip_prefix(root).unwrap().display().to_string();
                out.push((label, source));
            }
        }
    }

    let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap();
    let mut out = Vec::new();
    walk(root, &root.join("examples"), &mut out);
    walk(root, &root.join("mutual/tests"), &mut out);
    assert!(out.len() > 100, "the corpus lost its files");
    out
}

/// The declared type, variant, and function names of a file, and the text of each item.
fn declarations(source: &str) -> (Vec<String>, Vec<String>) {
    let root = syntax::parse_file(source).syntax();
    let mut names = Vec::new();
    let mut items = Vec::new();
    for item in root.children() {
        let item = match item.kind() {
            PUB_ITEM => item.first_child().unwrap_or(item),
            _ => item,
        };
        items.push(item.text().to_string());
        let idents = |n: &syntax::SyntaxNode| {
            n.children_with_tokens()
                .filter_map(syntax::SyntaxElement::into_token)
                .find(|t| t.kind() == IDENT)
                .map(|t| t.text().to_owned())
        };
        match item.kind() {
            STRUCT | ENUM => {
                for part in item.children() {
                    let head = match part.kind() {
                        APPLY => part.first_child(),
                        ATOM => Some(part),
                        _ => None,
                    };
                    names.extend(head.as_ref().and_then(idents));
                }
            }
            FN_DEF => names.extend(idents(&item)),
            _ => {}
        }
    }
    (names, items)
}

/// Deterministic mutations that collide with each declared name and each prelude name, placed
/// before and after the original items, and a repeat of each item.
fn mutations(source: &str) -> Vec<String> {
    let (mut names, items) = declarations(source);
    names.extend(["Option", "Some", "None"].map(String::from));
    names.sort();
    names.dedup();
    let mut out = Vec::new();
    for name in &names {
        for decl in [
            format!("enum Zz<{name}> {{ {name} }}"),
            format!("struct {name} {{}}"),
            format!("fn {name}() {{}}"),
            format!("enum {name} {{ Zz }}"),
        ] {
            out.push(format!("{decl}\n{source}"));
            out.push(format!("{source}\n{decl}"));
        }
    }
    for item in items {
        out.push(format!("{source}\n{item}"));
    }
    out
}

thread_local! {
    static CHECKING: Cell<bool> = const { Cell::new(false) };
}

/// Runs `f`, turning a panic into its message. Panics inside `f` print nothing, while the test's
/// own assertions still print through the default hook.
fn catch<T>(f: impl FnOnce() -> T) -> Result<T, String> {
    static HOOK: Once = Once::new();
    HOOK.call_once(|| {
        let default = panic::take_hook();
        panic::set_hook(Box::new(move |info| {
            if !CHECKING.get() {
                default(info);
            }
        }));
    });
    CHECKING.set(true);
    let result = panic::catch_unwind(panic::AssertUnwindSafe(f));
    CHECKING.set(false);
    result.map_err(|payload| {
        payload
            .downcast_ref::<String>()
            .cloned()
            .or_else(|| payload.downcast_ref::<&str>().map(ToString::to_string))
            .unwrap_or_default()
    })
}

/// A rendered diagnostic, with its message, notes, and help on separate lines.
struct Rendered {
    // Whether it came from file mode rather than a REPL `:load`.
    file: bool,
    span: Option<TextRange>,
    nonexhaustive: bool,
    text: String,
}

fn render(file: bool, d: mutual::Diagnostic) -> Rendered {
    let mut text = d.message;
    for (_, note) in d.notes {
        text += &format!("\nnote: {note}");
    }
    if let Some(help) = d.help {
        text += &format!("\nhelp: {help}");
    }
    Rendered {
        file,
        span: d.span,
        nonexhaustive: d.kind == DiagnosticKind::Type(infer::ErrorKind::NonExhaustive),
        text,
    }
}

/// Checks `source` as a file and as a REPL `:load`, returning every diagnostic, or the message
/// of a panic.
fn diagnostics(source: &str) -> Result<Vec<Rendered>, String> {
    catch(|| {
        let mut out: Vec<_> = check(source)
            .err()
            .into_iter()
            .flatten()
            .map(|d| render(true, d))
            .collect();
        if let Ok(tree) = syntax::parse_file(source).into_result() {
            let rejected = ReplSession::default().submit(tree, &mut std::io::sink());
            let errors = rejected.err().into_iter().flat_map(|r| r.diagnostics);
            out.extend(errors.map(|d| render(false, d)));
        }
        out
    })
}

/// The corpus files and their mutations, each with a label for failure messages.
fn corpus() -> Vec<(String, String)> {
    let mut out = Vec::new();
    for (path, source) in sources() {
        for (i, mutant) in mutations(&source).into_iter().enumerate() {
            out.push((format!("{path} (mutation {i})"), mutant));
        }
        out.push((path, source));
    }
    out
}

/// No input makes the checker panic, however its declarations collide.
#[test]
fn no_input_makes_the_checker_panic() {
    let failures: Vec<_> = corpus()
        .into_iter()
        .filter_map(|(label, source)| {
            let message = diagnostics(&source).err()?;
            Some(format!("{label}: panicked: {message}\n{source}"))
        })
        .collect();
    assert!(
        failures.is_empty(),
        "{} panics, first:\n{}",
        failures.len(),
        failures[0]
    );
}

/// Returns why a diagnostic text would confuse a reader: it spells an internal name, which
/// starts with `%`, or it prints two different types alike, as in ``expected `T`, found `T` ``.
fn confusing(text: &str) -> Option<&'static str> {
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '%' && chars.peek().is_some_and(|n| n.is_alphabetic() || *n == '_') {
            return Some("spells an internal name");
        }
    }
    let quoted = |text: &str, prefix: &str| {
        let rest = &text[text.find(prefix)? + prefix.len()..];
        Some(rest[..rest.find('`')?].to_owned())
    };
    let expected = quoted(text, "expected `")?;
    let found = quoted(text, "found `")?;
    (expected == found).then_some("prints two types alike")
}

/// Diagnostics speak in source names and never print two types alike.
#[test]
fn diagnostics_use_source_names() {
    // Each confusing text once, with the first input that produced it.
    let mut failures: Vec<(String, String)> = Vec::new();
    for (label, source) in corpus() {
        for d in diagnostics(&source).unwrap_or_default() {
            let Some(why) = confusing(&d.text) else {
                continue;
            };
            if failures.iter().all(|(text, _)| *text != d.text) {
                let failure = format!("{label}: the diagnostic {why}: {}", d.text);
                failures.push((d.text, failure));
            }
        }
    }
    let failures: Vec<_> = failures.into_iter().map(|(_, f)| f).collect();
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}

/// A missing pattern means the value it names in its match, so adding it as an arm removes that
/// report rather than naming another type's variant.
#[test]
fn missing_patterns_name_the_missing_value() {
    let mut failures = Vec::new();
    for (label, source) in corpus() {
        for d in diagnostics(&source).unwrap_or_default() {
            let (true, true, Some(span)) = (d.file, d.nonexhaustive, d.span) else {
                continue;
            };
            let witness = d.text.lines().next().unwrap();
            let witness = witness.strip_prefix("missing pattern: ").unwrap();
            let close = usize::from(span.start()) + source[span].rfind('}').unwrap();
            let arm = format!("\n{witness} -> panic()\n");
            let patched = format!("{}{arm}{}", &source[..close], &source[close..]);
            let added = TextRange::at((close as u32).into(), (arm.len() as u32).into());
            let again = diagnostics(&patched).unwrap_or_default();
            let bad = again.iter().filter(|e| e.file).find(|e| {
                e.span.is_some_and(|s| s.intersect(added).is_some())
                    || e.nonexhaustive && e.span == Some(span) && e.text == d.text
            });
            if let Some(e) = bad {
                failures.push(format!(
                    "{label}: adding the arm `{witness}` gives: {}\n---\n{patched}\n---",
                    e.text
                ));
            }
        }
    }
    assert!(
        failures.is_empty(),
        "{} misleading witnesses:\n{}",
        failures.len(),
        failures.join("\n")
    );
}
