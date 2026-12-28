use mutual::{check, eval, eval::RuntimeKind, Span};
use std::{env, fs, io, path::Path, process::ExitCode};

fn diagnostic(
    file: &Path,
    src: &str,
    index: &syntax::LineIndex,
    span: Span,
    category: impl std::fmt::Display,
    message: impl std::fmt::Display,
) {
    let (line, col) = index.line_col(span.start.try_into().unwrap());
    let width = src[span.start..span.end]
        .split('\n')
        .next()
        .unwrap()
        .chars()
        .count()
        .max(1);
    eprintln!(
        "{}:{line}:{}: {category}: {message}\n{}\n{}{}",
        file.display(),
        col,
        index.line_text(line).unwrap(),
        " ".repeat(col - 1),
        "^".repeat(width)
    );
}

fn main() -> ExitCode {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let usage = || {
        eprintln!("usage: mutual <check|run> <file>");
        ExitCode::from(2)
    };
    let [command, file] = args.as_slice() else {
        return usage();
    };
    if command != "check" && command != "run" {
        return usage();
    }
    let path = Path::new(file);
    let src = match fs::read_to_string(path) {
        Ok(s) => s,
        Err(e) => {
            diagnostic(
                path,
                "",
                &syntax::LineIndex::new(""),
                Span::default(),
                "error[Io]",
                e,
            );
            return ExitCode::from(1);
        }
    };
    let index = syntax::LineIndex::new(&src);
    let checked = match check(&src) {
        Ok(p) => p,
        Err(errors) => {
            for e in errors {
                diagnostic(
                    path,
                    &src,
                    &index,
                    e.span,
                    format_args!("error[{:?}]", e.kind),
                    e.message,
                );
                if let Some((span, label)) = e.related {
                    diagnostic(path, &src, &index, span, "note", label);
                }
                if let Some(help) = e.help {
                    eprintln!("help: {help}");
                }
            }
            return ExitCode::from(1);
        }
    };
    if command == "run" {
        if let Err(e) = eval(&checked, &mut io::stdout().lock()) {
            let entry = matches!(e.kind, RuntimeKind::MissingMain | RuntimeKind::InvalidMain);
            diagnostic(
                path,
                &src,
                &index,
                e.span,
                format_args!(
                    "{}[{:?}]",
                    if entry { "error" } else { "runtime error" },
                    e.kind
                ),
                e.kind,
            );
            return ExitCode::from(if entry { 1 } else { 3 });
        }
    }
    ExitCode::SUCCESS
}
