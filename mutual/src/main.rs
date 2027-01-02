mod repl;

use clap::{Parser, Subcommand};
use mutual::{check, eval, format, Diagnostic, DiagnosticKind, RuntimeKind};
use std::{
    fs,
    io::{self, IsTerminal, Read, Write},
    path::{Path, PathBuf},
    process::ExitCode,
};
use syntax::{LineIndex, TextRange};
use unicode_width::UnicodeWidthChar;

/// Check, run, or interactively evaluate Mutual code.
#[derive(Parser)]
#[command(version)]
struct Cli {
    #[command(subcommand)]
    mode: Mode,
}

#[derive(Subcommand)]
enum Mode {
    /// Parse and type check the file.
    Check { file: PathBuf },
    /// Type check the file and run its `main`.
    Run { file: PathBuf },
    /// Display a Mutual source file with terminal syntax highlighting.
    Highlight { file: PathBuf },
    /// Format Mutual source files in Rust style.
    Fmt {
        /// Check whether files are already formatted without modifying them.
        #[arg(long)]
        check: bool,
        /// Files to format in place (reads stdin and writes stdout if omitted or `-`).
        files: Vec<PathBuf>,
    },
    /// Evaluate one line at a time.
    Repl,
}

/// Writes a line to stderr, ignoring write errors such as a closed pipe.
macro_rules! stderr {
    ($($arg:tt)*) => {{
        let _ = writeln!(std::io::stderr(), $($arg)*);
    }};
}
pub(crate) use stderr;

/// Returns the terminal columns `text` occupies, counting wide characters such as Hangul twice.
fn display_width(text: &str) -> usize {
    text.chars().map(|c| c.width().unwrap_or(1)).sum()
}

fn location(
    file: &Path,
    src: &str,
    index: &LineIndex,
    span: TextRange,
    category: impl std::fmt::Display,
    message: impl std::fmt::Display,
) {
    let (line, col) = index.line_col(span.start());
    let source_line = index.line_text(line).unwrap();
    let mut indent = String::new();
    for c in index.line_prefix(span.start()).chars() {
        if c == '\t' {
            indent.push(c);
            continue;
        }
        indent.extend(std::iter::repeat_n(' ', c.width().unwrap_or(1)));
    }
    let width = display_width(src[span].split('\n').next().unwrap()).max(1);
    stderr!(
        "{}:{line}:{col}: {category}: {message}\n{}\n{}{}",
        file.display(),
        source_line,
        indent,
        "^".repeat(width)
    );
}

/// Prints a diagnostic and returns the process exit code it implies.
fn render(file: &Path, src: &str, index: &LineIndex, e: &Diagnostic) -> u8 {
    let (kind, code) = match &e.kind {
        DiagnosticKind::Syntax(_) => ("Parse".to_owned(), 1),
        DiagnosticKind::Lower(k) => (format!("{k:?}"), 1),
        DiagnosticKind::Ownership => ("Ownership".into(), 1),
        DiagnosticKind::Type(k) => (format!("{k:?}"), 1),
        DiagnosticKind::Entry(k) => (format!("{k:?}"), 1),
        DiagnosticKind::Runtime(k) => (format!("{k:?}"), 3),
    };
    let category = if code == 3 { "runtime error" } else { "error" };
    if let Some(span) = e.span {
        location(
            file,
            src,
            index,
            span,
            format!("{category}[{kind}]"),
            &e.message,
        );
    } else {
        stderr!("{}: {category}[{kind}]: {}", file.display(), e.message);
    }
    for (span, label) in &e.notes {
        location(file, src, index, *span, "note", label);
    }
    if let Some(help) = &e.help {
        stderr!("help: {help}");
    }
    code
}

fn color_enabled() -> bool {
    std::env::var_os("NO_COLOR").is_none_or(|value| value.is_empty())
}

fn run_fmt(check_only: bool, files: &[PathBuf]) -> ExitCode {
    if files.is_empty() || (files.len() == 1 && files[0].as_os_str() == "-") {
        let mut src = String::new();
        if let Err(e) = io::stdin().read_to_string(&mut src) {
            stderr!("<stdin>: error[Io]: {e}");
            return ExitCode::from(1);
        }
        let formatted = match format(&src) {
            Ok(out) => out,
            Err(errors) => {
                let index = LineIndex::new(&src);
                let stdin_path = Path::new("<stdin>");
                for e in &errors {
                    render(stdin_path, &src, &index, e);
                }
                if errors.len() > 1 {
                    stderr!("error: {} errors", errors.len());
                }
                return ExitCode::from(1);
            }
        };
        if check_only {
            if formatted != src {
                stderr!("<stdin>: not formatted");
                return ExitCode::from(1);
            }
            return ExitCode::SUCCESS;
        }
        let mut out = io::stdout().lock();
        if let Err(e) = out
            .write_all(formatted.as_bytes())
            .and_then(|()| out.flush())
        {
            stderr!("<stdin>: error[Io]: {e}");
            return ExitCode::FAILURE;
        }
        return ExitCode::SUCCESS;
    }

    let mut failed = false;
    for file in files {
        let path = file.as_path();
        let src = match fs::read_to_string(path) {
            Ok(s) => s,
            Err(e) => {
                stderr!("{}: error[Io]: {e}", path.display());
                failed = true;
                continue;
            }
        };
        let formatted = match format(&src) {
            Ok(out) => out,
            Err(errors) => {
                let index = LineIndex::new(&src);
                for e in &errors {
                    render(path, &src, &index, e);
                }
                if errors.len() > 1 {
                    stderr!("error: {} errors", errors.len());
                }
                failed = true;
                continue;
            }
        };
        if formatted == src {
            continue;
        }
        if check_only {
            stderr!("{}: not formatted", path.display());
            failed = true;
        } else if let Err(e) = fs::write(path, formatted) {
            stderr!("{}: error[Io]: {e}", path.display());
            failed = true;
        }
    }

    if failed {
        ExitCode::from(1)
    } else {
        ExitCode::SUCCESS
    }
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let file = match &cli.mode {
        Mode::Check { file } | Mode::Run { file } | Mode::Highlight { file } => file,
        Mode::Fmt { check, files } => return run_fmt(*check, files),
        Mode::Repl => {
            return match repl::run() {
                Ok(true) => ExitCode::SUCCESS,
                Ok(false) => ExitCode::from(1),
                Err(e) => {
                    stderr!("repl: {e}");
                    ExitCode::FAILURE
                }
            }
        }
    };

    let path = file.as_path();
    let src = match fs::read_to_string(path) {
        Ok(s) => s,
        Err(e) => {
            stderr!("{}: error[Io]: {e}", path.display());
            return ExitCode::from(1);
        }
    };

    if matches!(cli.mode, Mode::Highlight { .. }) {
        let mut out = io::stdout().lock();
        let text = if out.is_terminal() && color_enabled() {
            tree_sitter_mutual::Highlighter::default().highlight(&src)
        } else {
            std::borrow::Cow::Borrowed(src.as_str())
        };
        if let Err(error) = out.write_all(text.as_bytes()).and_then(|()| out.flush()) {
            stderr!("{}: error[Io]: {error}", path.display());
            return ExitCode::FAILURE;
        }
        return ExitCode::SUCCESS;
    }

    let index = LineIndex::new(&src);
    let checked = match check(&src) {
        Ok(p) => p,
        Err(errors) => {
            for e in &errors {
                render(path, &src, &index, e);
            }
            if errors.len() > 1 {
                stderr!("error: {} errors", errors.len());
            }
            return ExitCode::from(1);
        }
    };

    if matches!(cli.mode, Mode::Run { .. }) {
        // Keep each print line-buffered even when stdout is redirected.
        // ref: https://github.com/rust-lang/rust/issues/60673
        let mut out = io::LineWriter::new(io::stdout().lock());
        let result = eval(&checked, &mut out);
        let flushed = out.flush();
        if let Err(e) = result {
            return ExitCode::from(render(path, &src, &index, &e));
        }
        if flushed.is_err() {
            let kind = RuntimeKind::Output;
            let e = Diagnostic::new(DiagnosticKind::Runtime(kind), None, kind.to_string());
            return ExitCode::from(render(path, &src, &index, &e));
        }
    }

    ExitCode::SUCCESS
}
