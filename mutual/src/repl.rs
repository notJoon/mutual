mod highlight;

use super::{render, stderr};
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
    /// Number of accepted inputs in `before`.
    inputs: usize,
}

const COMMANDS: &str = ":load <path>  Load or switch files\n\
                        :cancel       Discard the unfinished input\n\
                        :help         List the commands\n\
                        clear         Clear the screen\n\
                        exit, :quit   Quit the REPL";

enum Command<'a> {
    Load(&'a Path),
    Cancel,
    Help,
    Quit,
}

/// Parses a line starting with `:`. An unknown name yields `None`, and misuse yields a message and
/// its help.
fn command(line: &str) -> Option<Result<Command<'_>, (String, String)>> {
    let (name, args) = line
        .split_once(char::is_whitespace)
        .map_or((line, ""), |(name, args)| (name, args.trim()));
    let command = match name {
        ":load" if args.is_empty() => {
            let help = "write `:load <path>`".into();
            return Some(Err(("`:load` requires a path".into(), help)));
        }
        ":load" => return Some(Ok(Command::Load(Path::new(args)))),
        ":cancel" => Command::Cancel,
        ":help" => Command::Help,
        ":quit" => Command::Quit,
        _ => return None,
    };
    if !args.is_empty() {
        let help = format!("write `{name}` on its own");
        return Some(Err((format!("`{name}` takes no arguments"), help)));
    }
    Some(Ok(command))
}

const COMMAND_HELP: &str = "the commands are `:load <path>`, `:cancel`, `:help` and `:quit`";

fn command_error(message: &str, help: &str) {
    stderr!("<repl>: error[Command]: {message}");
    stderr!("help: {help}");
}

/// Diagnostics use offsets in the combined session source, but users need locations in their input or file.
/// A span in an earlier accepted input is shown relative to that input.
fn report(
    src: &str,
    errors: Vec<Diagnostic>,
    input: TextRange,
    path: &Path,
    loaded: Option<&LoadedFile>,
    earlier: &[TextRange],
) -> io::Result<()> {
    let mut indices = HashMap::new();
    for mut error in errors {
        if error.kind == DiagnosticKind::Runtime(RuntimeKind::Output) {
            return Err(io::Error::other(error.message));
        }
        let (range, file) = std::iter::once((input, path))
            .chain(loaded.map(|file| (file.range, file.path.as_path())))
            .chain(earlier.iter().map(|range| (*range, Path::new("<repl>"))))
            .find(|(range, _)| {
                error.span.is_none_or(|s| range.contains_range(s))
                    && error.notes.iter().all(|(s, _)| range.contains_range(*s))
            })
            .unwrap_or((
                TextRange::up_to(TextSize::of(src)),
                Path::new("<repl session>"),
            ));
        error.span = error.span.map(|s| s - range.start());
        for (span, _) in &mut error.notes {
            *span -= range.start();
        }
        let source = &src[range];
        let index = indices
            .entry(range)
            .or_insert_with(|| LineIndex::new(source));
        render(file, source, index, &error);
    }
    Ok(())
}

/// Runs the REPL and returns whether a piped session had no failed input.
pub(super) fn run() -> io::Result<bool> {
    let stdin = io::stdin();
    let mut editor = if stdin.is_terminal() && io::stdout().is_terminal() {
        let mut editor = Editor::<highlight::MutualHighlighter, DefaultHistory>::new()
            .map_err(io::Error::other)?;
        if super::color_enabled() {
            editor.set_helper(Some(highlight::MutualHighlighter::default()));
        }
        writeln!(io::stdout(), "{COMMANDS}")?;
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
    // Session source ranges of the accepted inputs, in submission order.
    let mut inputs: Vec<TextRange> = Vec::new();
    let mut failed = false;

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
        let trimmed = line.trim();
        let mut file = None;
        if trimmed.starts_with(':') {
            match command(trimmed) {
                Some(Ok(Command::Quit)) => return Ok(editor.is_some() || !failed),
                Some(Ok(Command::Help)) => {
                    writeln!(out, "{COMMANDS}")?;
                    continue;
                }
                Some(Ok(Command::Cancel)) if pending.is_empty() => {
                    stderr!("nothing to cancel");
                    continue;
                }
                Some(Ok(Command::Cancel)) => {
                    pending.clear();
                    continue;
                }
                Some(Ok(Command::Load(_))) if !pending.is_empty() => {
                    failed = true;
                    command_error(
                        "`:load` cannot run while input is unfinished",
                        "finish the input, or discard it with `:cancel`",
                    );
                    continue;
                }
                Some(Ok(Command::Load(path))) => file = Some(path),
                Some(Err((message, help))) => {
                    failed = true;
                    command_error(&message, &help);
                    continue;
                }
                None if pending.is_empty() => {
                    failed = true;
                    let name = trimmed.split(char::is_whitespace).next().unwrap();
                    command_error(&format!("unknown command `{name}`"), COMMAND_HELP);
                    continue;
                }
                // A continuation line can start with `:`, such as the annotation in `(e\n: u8)`.
                None => {}
            }
        } else if pending.is_empty() {
            match trimmed {
                "exit" => return Ok(editor.is_some() || !failed),
                "clear" => {
                    if let Some(editor) = &mut editor {
                        editor.clear_screen().map_err(io::Error::other)?;
                    }
                    continue;
                }
                "" => continue,
                comment if comment.starts_with("//") && !comment.contains('\n') => continue,
                _ => {}
            }
        }
        let path = file.unwrap_or(Path::new("<repl>"));
        let submission = if let Some(path) = file {
            let source = match fs::read_to_string(path) {
                Ok(source) => source,
                Err(error) => {
                    failed = true;
                    stderr!("{}: error[Io]: {error}", path.display());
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
                failed = true;
                report(
                    &input,
                    errors.into_iter().map(Diagnostic::from).collect(),
                    TextRange::up_to(TextSize::of(input.as_str())),
                    path,
                    None,
                    &[],
                )?;
                continue;
            }
            Submission::Complete(input, tree) => (input, tree),
        };
        if let Some(file) = file {
            let base = loaded.as_ref().map_or(&session, |old| &old.before);
            let kept = loaded.as_ref().map_or(inputs.len(), |old| old.inputs);
            let range = base.next_range(&input);
            let mut candidate = base.clone();
            match candidate.submit(tree, &mut io::sink()) {
                Ok(_) => {
                    let previous = std::mem::replace(&mut session, candidate);
                    // The first load's prior session stays the base for later file switches.
                    let before = loaded.take().map_or(previous, |old| old.before);
                    inputs.truncate(kept);
                    loaded = Some(LoadedFile {
                        path: file.to_owned(),
                        range,
                        before,
                        inputs: kept,
                    });
                }
                Err(rejected) => {
                    failed = true;
                    let earlier = &inputs[..kept];
                    report(
                        &rejected.source,
                        rejected.diagnostics,
                        range,
                        path,
                        None,
                        earlier,
                    )?;
                }
            }
            continue;
        }

        let range = session.next_range(&input);
        let result = session.submit(tree, &mut out);
        out.flush()?;
        match result {
            Ok(_) => inputs.push(range),
            Err(rejected) => {
                failed = true;
                report(
                    &rejected.source,
                    rejected.diagnostics,
                    range,
                    path,
                    loaded.as_ref(),
                    &inputs,
                )?;
            }
        }
    }
    if !pending.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "incomplete input at end of session",
        ));
    }
    Ok(editor.is_some() || !failed)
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
