use mutual::{check, eval, eval::RuntimeKind, Span};
use std::{env, fs, io, path::Path, process::ExitCode};

fn diagnostic(
    file: &Path,
    src: &str,
    span: Span,
    category: &str,
    kind: impl std::fmt::Display,
    message: impl std::fmt::Display,
) {
    let prefix = &src[..span.start];
    let start = prefix.rfind('\n').map_or(0, |i| i + 1);
    let end = src[span.start..]
        .find('\n')
        .map_or(src.len(), |i| span.start + i);
    let line = prefix.bytes().filter(|b| *b == b'\n').count() + 1;
    let col = src[start..span.start].chars().count();
    let width = src[span.start..span.end.min(end)].chars().count().max(1);
    eprintln!(
        "{}:{line}:{}: {category}[{kind}]: {message}\n{}\n{}{}",
        file.display(),
        col + 1,
        src[start..end].trim_end_matches('\r'),
        " ".repeat(col),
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
            diagnostic(path, "", Span::default(), "error", "Io", e);
            return ExitCode::from(1);
        }
    };
    let checked = match check(&src) {
        Ok(p) => p,
        Err(errors) => {
            for e in errors {
                diagnostic(
                    path,
                    &src,
                    e.span,
                    "error",
                    format!("{:?}", e.kind),
                    e.message,
                );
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
                e.span,
                if entry { "error" } else { "runtime error" },
                format!("{:?}", e.kind),
                e.kind,
            );
            return ExitCode::from(if entry { 1 } else { 3 });
        }
    }
    ExitCode::SUCCESS
}
