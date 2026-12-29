mod highlight;

use super::render;
use mutual::{Diagnostic, DiagnosticKind, ReplSession, RuntimeKind};
use rustyline::{error::ReadlineError, history::DefaultHistory, Editor};
use std::{
    collections::HashMap,
    fs,
    io::{self, BufRead, IsTerminal, Write},
    path::{Path, PathBuf},
};
use syntax::{ErrorKind, LineIndex, SyntaxKind, TextRange, TextSize};

enum Submission {
    Incomplete(syntax::SyntaxNode),
    Invalid(String, Vec<syntax::Error>),
    Complete(String, syntax::SyntaxNode),
}

fn push_line(pending: &mut String, line: &str) -> Submission {
    if !pending.is_empty() {
        pending.push('\n');
    }
    pending.push_str(line.trim_end_matches(['\r', '\n']));
    let parsed = syntax::parse_submission(pending);
    if parsed.errors.is_empty() {
        return Submission::Complete(std::mem::take(pending), parsed.syntax());
    }
    if parsed.errors.iter().all(|e| {
        usize::from(e.span.start()) == pending.len()
            && matches!(
                e.kind,
                ErrorKind::Unexpected {
                    found: SyntaxKind::EOF,
                    ..
                } | ErrorKind::UnclosedDelimiter { .. }
            )
    }) {
        return Submission::Incomplete(parsed.syntax());
    }
    Submission::Invalid(std::mem::take(pending), parsed.errors)
}

fn continuation_indent(tree: &syntax::SyntaxNode) -> String {
    let mut depth = 0usize;
    for element in tree.descendants_with_tokens() {
        match element.kind() {
            SyntaxKind::L_BRACE | SyntaxKind::L_PAREN | SyntaxKind::L_BRACK => depth += 1,
            SyntaxKind::R_BRACE | SyntaxKind::R_PAREN | SyntaxKind::R_BRACK => {
                depth = depth.saturating_sub(1)
            }
            _ => {}
        }
    }
    "    ".repeat(depth)
}

/// Marks which declarations and statements predate the file so the next load can preserve them.
struct LoadedFile {
    path: PathBuf,
    range: TextRange,
    before: ReplSession,
}

/// Diagnostics use offsets in the combined session source, but users need locations in their input or file.
fn report(
    src: &str,
    errors: Vec<Diagnostic>,
    input: TextRange,
    path: &Path,
    loaded: Option<&LoadedFile>,
) -> io::Result<()> {
    let mut indices = HashMap::new();
    for mut error in errors {
        if error.kind == DiagnosticKind::Runtime(RuntimeKind::Output) {
            return Err(io::Error::other(error.message));
        }
        let (range, file) = std::iter::once((input, path))
            .chain(loaded.map(|file| (file.range, file.path.as_path())))
            .find(|(range, _)| {
                error.span.is_none_or(|s| range.contains_range(s))
                    && error.related.is_none_or(|(s, _)| range.contains_range(s))
            })
            .unwrap_or((
                TextRange::up_to(TextSize::of(src)),
                Path::new("<repl session>"),
            ));
        error.span = error.span.map(|s| s - range.start());
        error.related = error.related.map(|(s, label)| (s - range.start(), label));
        let source = &src[range];
        let index = indices
            .entry(range)
            .or_insert_with(|| LineIndex::new(source));
        render(file, source, index, &error);
    }
    Ok(())
}

pub(super) fn run() -> io::Result<()> {
    let stdin = io::stdin();
    let mut editor = if stdin.is_terminal() && io::stdout().is_terminal() {
        let mut editor = Editor::<highlight::MutualHighlighter, DefaultHistory>::new()
            .map_err(io::Error::other)?;
        if super::color_enabled() {
            editor.set_helper(Some(highlight::MutualHighlighter::default()));
        }
        writeln!(
            io::stdout(),
            ":load <path>  Load or switch files\n\
             clear         Clear the screen\n\
             exit          Quit the REPL"
        )?;
        Some(editor)
    } else {
        None
    };
    let mut out = io::stdout().lock();
    let mut line = String::new();
    let mut pending = String::new();
    let mut indent = String::new();
    let mut session = ReplSession::default();
    let mut loaded: Option<LoadedFile> = None;

    loop {
        line.clear();
        let prompt = if pending.is_empty() {
            "mutual> "
        } else {
            "...> "
        };
        if let Some(editor) = &mut editor {
            if let Some(helper) = editor.helper_mut() {
                helper.pending.clone_from(&pending);
            }
            let input = editor.readline_with_initial(prompt, (&indent, ""));
            indent.clear();
            match input {
                Ok(input) => line = input,
                Err(ReadlineError::Interrupted) => {
                    pending.clear();
                    continue;
                }
                Err(ReadlineError::Eof) => break,
                Err(error) => return Err(io::Error::other(error)),
            }
        } else if stdin.lock().read_line(&mut line)? == 0 {
            break;
        }
        let mut file = None;
        if pending.is_empty() {
            match line.trim() {
                "exit" | ":quit" => return Ok(()),
                "clear" => {
                    if let Some(editor) = &mut editor {
                        editor.clear_screen().map_err(io::Error::other)?;
                    }
                    continue;
                }
                "" => continue,
                ":load" => {
                    eprintln!("usage: :load <path>");
                    continue;
                }
                comment if comment.starts_with("//") && !comment.contains('\n') => continue,
                command => {
                    if let Some((":load", path)) = command.split_once(char::is_whitespace) {
                        file = Some(Path::new(path.trim_start()));
                    }
                }
            }
        } else if line.trim() == ":cancel" {
            pending.clear();
            continue;
        }
        let path = file.unwrap_or(Path::new("<repl>"));
        let submission = if let Some(path) = file {
            let source = match fs::read_to_string(path) {
                Ok(source) => source,
                Err(error) => {
                    eprintln!("{}: error[Io]: {error}", path.display());
                    continue;
                }
            };
            match syntax::parse_file(&source).into_result() {
                Ok(tree) => Submission::Complete(source, tree),
                Err(errors) => Submission::Invalid(source, errors),
            }
        } else {
            push_line(&mut pending, &line)
        };
        let (input, tree) = match submission {
            Submission::Incomplete(tree) => {
                if editor.is_some() {
                    indent = continuation_indent(&tree);
                }
                continue;
            }
            Submission::Invalid(input, errors) => {
                report(
                    &input,
                    errors.into_iter().map(Diagnostic::from).collect(),
                    TextRange::up_to(TextSize::of(input.as_str())),
                    path,
                    None,
                )?;
                continue;
            }
            Submission::Complete(input, tree) => (input, tree),
        };
        if let Some(file) = file {
            let base = loaded.as_ref().map_or(&session, |old| &old.before);
            let range = base.next_range(&input);
            let mut candidate = base.clone();
            match candidate.submit(tree, &mut io::sink()) {
                Ok(_) => {
                    let previous = std::mem::replace(&mut session, candidate);
                    // The first load's prior session stays the base for later file switches.
                    let before = loaded.take().map_or(previous, |old| old.before);
                    loaded = Some(LoadedFile {
                        path: file.to_owned(),
                        range,
                        before,
                    });
                }
                Err(rejected) => report(&rejected.source, rejected.diagnostics, range, path, None)?,
            }
            continue;
        }

        let range = session.next_range(&input);
        let result = session.submit(tree, &mut out);
        out.flush()?;
        if let Err(rejected) = result {
            report(
                &rejected.source,
                rejected.diagnostics,
                range,
                path,
                loaded.as_ref(),
            )?;
        }
    }
    if !pending.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "incomplete input at end of session",
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn continuation_indent_follows_unclosed_delimiters() {
        let mut pending = String::new();
        for (line, indent) in [
            ("fn answer() -> i32 {", "    "),
            ("    if true { // }", "        "),
            ("        print(\"}([\")", "        "),
            ("        42", "        "),
            ("    }", "    "),
        ] {
            let Submission::Incomplete(tree) = push_line(&mut pending, line) else {
                panic!("expected incomplete input after {line}");
            };
            assert_eq!(continuation_indent(&tree), indent, "{line}");
        }
    }
}
