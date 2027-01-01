//! Guards that run every `.mt` file in the repository, and mutations of each that declare
//! colliding names, through the checker in file and REPL `:load` modes.
use mutual::{check, ReplSession};
use std::{cell::Cell, fs, panic, path::Path, sync::Once};
use syntax::SyntaxKind::*;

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

/// Checks `source` as a file and as a REPL `:load`, returning every rendered diagnostic, or the
/// message of a panic.
fn diagnostics(source: &str) -> Result<Vec<String>, String> {
    catch(|| {
        let render = |d: mutual::Diagnostic| {
            let mut text = d.message;
            for (_, note) in d.notes {
                text += &format!("\nnote: {note}");
            }
            if let Some(help) = d.help {
                text += &format!("\nhelp: {help}");
            }
            text
        };
        let mut out: Vec<String> = check(source)
            .err()
            .into_iter()
            .flatten()
            .map(render)
            .collect();
        if let Ok(tree) = syntax::parse_file(source).into_result() {
            let rejected = ReplSession::default().submit(tree, &mut std::io::sink());
            out.extend(
                rejected
                    .err()
                    .into_iter()
                    .flat_map(|r| r.diagnostics)
                    .map(render),
            );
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
