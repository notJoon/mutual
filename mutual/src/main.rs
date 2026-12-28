use clap::{Parser, ValueEnum};
use mutual::{check, eval, Diagnostic, DiagnosticKind, RuntimeKind};
use std::{
    fs,
    io::{self, IsTerminal, Write},
    path::{Path, PathBuf},
    process::ExitCode,
};
use syntax::{LineIndex, TextRange};

/// Check or run a mutual program.
#[derive(Parser)]
#[command(version)]
struct Cli {
    mode: Mode,
    file: PathBuf,
}

#[derive(Clone, Copy, PartialEq, Eq, ValueEnum)]
enum Mode {
    /// Parse and type check the file.
    Check,
    /// Type check the file and run its `main`.
    Run,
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
    let indent: String = index
        .line_prefix(span.start())
        .chars()
        .map(|c| if c == '\t' { c } else { ' ' })
        .collect();
    let width = src[span].split('\n').next().unwrap().chars().count().max(1);
    eprintln!(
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
        eprintln!("{}: {category}[{kind}]: {}", file.display(), e.message);
    }
    if let Some((span, label)) = e.related {
        location(file, src, index, span, "note", label);
    }
    if let Some(help) = e.help {
        eprintln!("help: {help}");
    }
    code
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let path = cli.file.as_path();
    let src = match fs::read_to_string(path) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("{}: error[Io]: {e}", path.display());
            return ExitCode::from(1);
        }
    };
    let index = LineIndex::new(&src);
    let checked = match check(&src) {
        Ok(p) => p,
        Err(errors) => {
            for e in errors {
                render(path, &src, &index, &e);
            }
            return ExitCode::from(1);
        }
    };
    if cli.mode == Mode::Run {
        let stdout = io::stdout();
        // Someone watching a terminal must see each line when it is printed; pipes and files
        // take bulk writes. Either way, flush before reporting anything.
        let (result, flushed) = if stdout.is_terminal() {
            let mut out = stdout.lock();
            (eval(&checked, &mut out), out.flush())
        } else {
            // FIXME: 파이프에서는 print 출력이 늦고 쓰기 오류가 해당 print 위치로 보고되지 않는다. IO 설계에서 다시 다룬다.
            let mut out = io::BufWriter::with_capacity(64 * 1024, stdout.lock());
            (eval(&checked, &mut out), out.flush())
        };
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
