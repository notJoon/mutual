use std::{
    fs,
    path::{Path, PathBuf},
    process::{Child, Command, Output, Stdio},
};

fn mutual() -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_mutual"));
    command.current_dir(Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap());
    command
}

fn cli(args: &[&str]) -> Output {
    mutual().args(args).output().unwrap()
}

#[test]
fn usage_and_check() {
    for args in [&[][..], &["wat", "x"], &["run"], &["check", "a", "b"]] {
        let o = cli(args);
        assert_eq!(o.status.code(), Some(2));
        assert!(!o.stderr.is_empty());
    }
    let o = cli(&["check", "examples/hello.mt"]);
    assert!(o.status.success() && o.stdout.is_empty() && o.stderr.is_empty());
}

#[test]
fn highlight_preserves_source_when_piped() {
    let o = cli(&["highlight", "examples/point.mt"]);
    assert!(o.status.success() && o.stderr.is_empty());
    assert_eq!(o.stdout, include_bytes!("../../examples/point.mt"));
}

#[test]
fn golden() {
    for name in [
        "tree",
        "state",
        "point",
        "errors/nonexhaustive",
        "hello",
        "fib",
        "gcd",
        "sum",
        "higher_rank",
        "rank3",
        "church",
        "poly_return",
        "poly_data",
        "dlist",
        "arena",
        "parity",
        "errors/overflow",
        "errors/poly_overflow",
        "errors/ambiguous",
        "errors/arity",
    ] {
        let path = format!("examples/{name}.mt");
        let o = cli(&["run", &path]);
        let code = if name.ends_with("overflow") {
            3
        } else if name.starts_with("errors/") {
            1
        } else {
            0
        };
        assert_eq!(
            o.status.code(),
            Some(code),
            "{name}: {}",
            String::from_utf8_lossy(&o.stderr)
        );
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join(&path)
            .with_extension(if code == 0 { "out" } else { "err" });
        let (actual, empty) = if code == 0 {
            (o.stdout, o.stderr)
        } else {
            (o.stderr, o.stdout)
        };
        assert!(empty.is_empty());
        let expected = fs::read(fixture).unwrap();
        assert_eq!(actual, expected, "{name}");

        let mut session = format!(":load {path}\n");
        if code != 1 {
            session.push_str("main()\n");
        }
        let loaded = repl(session.as_bytes());
        assert_eq!(loaded.status.code(), Some(i32::from(code != 0)), "{name}");
        if code == 0 {
            assert!(
                loaded.stderr.is_empty(),
                "{}",
                String::from_utf8_lossy(&loaded.stderr)
            );
            assert_eq!(loaded.stdout, expected, "{name}");
        } else {
            assert!(loaded.stdout.is_empty(), "{name}");
            assert_eq!(loaded.stderr, expected, "{name}");
        }
    }
}

#[test]
fn parse_help() {
    let file = std::env::temp_dir().join(format!("mutual-help-{}.mt", std::process::id()));
    fs::write(&file, "fn f()\n{}").unwrap();
    let o = cli(&["check", file.to_str().unwrap()]);
    fs::remove_file(file).unwrap();
    assert_eq!(o.status.code(), Some(1));
    assert!(String::from_utf8(o.stderr)
        .unwrap()
        .lines()
        .any(|line| line == "help: move `{` onto the `fn` line"));
}

#[test]
fn parse_error_shows_related_location() {
    let file = std::env::temp_dir().join(format!("mutual-related-{}.mt", std::process::id()));
    fs::write(&file, "fn f() { a < b < c }").unwrap();
    let o = cli(&["check", file.to_str().unwrap()]);
    fs::remove_file(file).unwrap();
    assert_eq!(o.status.code(), Some(1));
    let stderr = String::from_utf8(o.stderr).unwrap();
    assert!(stderr.contains(":1:16: error[Parse]"), "{stderr}");
    assert!(
        stderr.contains(":1:12: note: previous operator here"),
        "{stderr}"
    );
}

#[test]
fn missing_main_has_no_location() {
    let file = std::env::temp_dir().join(format!("mutual-entry-{}.mt", std::process::id()));
    fs::write(&file, "fn helper() {}").unwrap();
    let o = cli(&["run", file.to_str().unwrap()]);
    fs::remove_file(&file).unwrap();
    assert_eq!(o.status.code(), Some(1));
    assert!(o.stdout.is_empty());
    assert_eq!(
        String::from_utf8(o.stderr).unwrap(),
        format!(
            "{}: error[MissingMain]: missing main function\n",
            file.display()
        )
    );
}

#[test]
fn underline_preserves_tabs() {
    let file = std::env::temp_dir().join(format!("mutual-tabs-{}.mt", std::process::id()));
    fs::write(&file, "fn f() {\n\tprint(\tmissing)\n}").unwrap();
    let o = cli(&["check", file.to_str().unwrap()]);
    fs::remove_file(file).unwrap();
    assert_eq!(o.status.code(), Some(1));
    let stderr = String::from_utf8(o.stderr).unwrap();
    assert!(stderr.contains(":2:9: error[UnboundVariable]"), "{stderr}");
    assert!(
        stderr.contains("\n\tprint(\tmissing)\n\t      \t^^^^^^^\n"),
        "{stderr}"
    );
}

#[cfg(unix)]
fn terminal_pair() -> (fs::File, fs::File) {
    use std::{
        ffi::{c_char, CStr},
        fs::{File, OpenOptions},
        os::fd::FromRawFd,
    };
    extern "C" {
        fn posix_openpt(flags: i32) -> i32;
        fn grantpt(fd: i32) -> i32;
        fn unlockpt(fd: i32) -> i32;
        fn ptsname(fd: i32) -> *mut c_char;
    }
    const O_RDWR: i32 = 2;

    // ptsname may return a shared buffer; copy it before another test opens a PTY.
    static OPEN: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _guard = OPEN.lock().unwrap();
    // SAFETY: standard POSIX pseudo-terminal setup. `posix_openpt` returns a fresh descriptor
    // that `File` takes ownership of, and `ptsname` points at a NUL-terminated path that is
    // copied before any other call.
    let (controller, path) = unsafe {
        let fd = posix_openpt(O_RDWR);
        assert!(fd >= 0, "posix_openpt failed");
        assert_eq!(grantpt(fd), 0);
        assert_eq!(unlockpt(fd), 0);
        let path = ptsname(fd);
        assert!(!path.is_null(), "ptsname failed");
        let path = CStr::from_ptr(path).to_str().unwrap().to_owned();
        (File::from_raw_fd(fd), path)
    };
    let terminal = OpenOptions::new()
        .read(true)
        .write(true)
        .open(path)
        .unwrap();
    (controller, terminal)
}

fn run_print_loop(name: &str, stdout: Stdio) -> (Child, PathBuf) {
    let file = std::env::temp_dir().join(format!("mutual-{name}-{}.mt", std::process::id()));
    fs::write(&file, "fn main() { print(true); loop {} }").unwrap();
    let child = mutual()
        .args(["run", file.to_str().unwrap()])
        .stdin(Stdio::null())
        .stdout(stdout)
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    (child, file)
}

fn first_line(
    mut child: Child,
    reader: impl std::io::Read + Send + 'static,
    file: PathBuf,
) -> Option<String> {
    use std::{
        io::{BufRead, BufReader},
        sync::mpsc,
        thread,
        time::Duration,
    };

    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        let mut line = String::new();
        let _ = BufReader::new(reader).read_line(&mut line);
        let _ = tx.send(line);
    });
    let line = rx.recv_timeout(Duration::from_secs(10)).ok();
    child.kill().unwrap();
    child.wait().unwrap();
    fs::remove_file(file).unwrap();
    line
}

#[cfg(unix)]
#[test]
fn terminal_output_appears_while_the_program_runs() {
    let (controller, terminal) = terminal_pair();
    let (child, file) = run_print_loop("tty", terminal.into());
    let line = first_line(child, controller, file);
    assert_eq!(line.as_deref().map(str::trim_end), Some("true"));
}

#[test]
fn pipe_output_appears_while_the_program_runs() {
    let (mut child, file) = run_print_loop("pipe", Stdio::piped());
    let stdout = child.stdout.take().unwrap();
    assert_eq!(first_line(child, stdout, file).as_deref(), Some("true\n"));
}

#[cfg(unix)]
fn closed_stdout() -> Stdio {
    // On macOS, `std::io::pipe` sets `FD_CLOEXEC` after `pipe`, so a sibling test spawning a
    // child can inherit the reader and keep the pipe open. Shutting down the write end of a
    // socket pair makes the first write fail with `BrokenPipe` regardless of inherited fds.
    let (_reader, writer) = std::os::unix::net::UnixStream::pair().unwrap();
    writer.shutdown(std::net::Shutdown::Write).unwrap();
    std::os::fd::OwnedFd::from(writer).into()
}

#[cfg(not(unix))]
fn closed_stdout() -> Stdio {
    let (reader, writer) = std::io::pipe().unwrap();
    drop(reader);
    writer.into()
}

#[test]
fn closed_pipe_reports_the_first_print_location() {
    let file = std::env::temp_dir().join(format!("mutual-closed-pipe-{}.mt", std::process::id()));
    fs::write(&file, "fn main() { print(1u8); print(2u8) }").unwrap();
    let o = mutual()
        .args(["run", file.to_str().unwrap()])
        .stdout(closed_stdout())
        .output()
        .unwrap();
    fs::remove_file(file).unwrap();
    assert_eq!(o.status.code(), Some(3));
    let stderr = String::from_utf8(o.stderr).unwrap();
    assert!(stderr.contains(":1:13: runtime error[Output]"), "{stderr}");
}

#[cfg(unix)]
#[test]
fn repl_evaluates_code_pasted_after_a_comment() {
    use std::{
        io::{Read, Write},
        sync::mpsc,
        thread,
        time::Duration,
    };

    let (mut controller, terminal) = terminal_pair();
    let mut child = Command::new(env!("CARGO_BIN_EXE_mutual"))
        .arg("repl")
        .env("TERM", "xterm-256color")
        .env("NO_COLOR", "1")
        .stdin(terminal.try_clone().unwrap())
        .stdout(terminal.try_clone().unwrap())
        .stderr(terminal)
        .spawn()
        .unwrap();
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        fn read_through(terminal: &mut fs::File, marker: &[u8]) -> std::io::Result<Vec<u8>> {
            let mut output = Vec::new();
            let mut byte = [0];
            while !output.ends_with(marker) {
                terminal.read_exact(&mut byte)?;
                output.push(byte[0]);
            }
            Ok(output)
        }
        read_through(&mut controller, b"mutual> ").unwrap();
        controller
            .write_all(b"\x1b[200~// note\nprint(1u8 + 1)\x1b[201~\r")
            .unwrap();
        // Rustyline disables bracketed paste on Enter before the REPL evaluates the buffer.
        read_through(&mut controller, b"\x1b[?2004l").unwrap();
        let output = read_through(&mut controller, b"mutual> ").unwrap();
        let _ = tx.send(output);
    });
    let transcript = rx.recv_timeout(Duration::from_secs(10));
    child.kill().unwrap();
    child.wait().unwrap();
    let transcript = String::from_utf8_lossy(&transcript.unwrap()).into_owned();
    assert!(transcript.lines().any(|line| line == "2"), "{transcript:?}");
}

fn repl(input: &[u8]) -> Output {
    use std::{io::Write, process::Stdio};

    let mut child = mutual()
        .arg("repl")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(input).unwrap();
    child.wait_with_output().unwrap()
}

#[test]
fn repl_load_preserves_the_meaning_of_earlier_bindings() {
    let file = std::env::temp_dir().join(format!("mutual-rebind-{}.mt", std::process::id()));
    fs::write(
        &file,
        "enum Color { choose(bool) }\nfn unbox(x: Box<u8>) -> u8 { 99 }",
    )
    .unwrap();
    let input = format!(
        "fn choose(x: bool) -> bool {{ !x }}\n\
         fn old() {{ print(choose(true)) }}\n\
         x = choose(true)\nn = unbox(box(3u8))\n\
         :load {}\nx\nold()\nn\nchoose(true)\nunbox(box(3u8))\n\
         :load examples/hello.mt\nx\nn\nchoose(true)\n",
        file.display()
    );
    let output = repl(input.as_bytes());
    fs::remove_file(file).unwrap();
    assert!(output.status.success());
    assert!(
        output.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        output.stdout,
        b"false\nfalse\n3\nchoose(true)\n99\nfalse\n3\nfalse\n"
    );
}

#[test]
fn repl_preserves_primitive_types_when_a_later_type_shadows_them() {
    let output = repl(
        b"struct Flag { value: bool }\nf = Flag { value: true }\n\
        struct bool { flag: Flag }\nb = bool { flag: f }\nb.flag.value\n",
    );
    assert!(
        output.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(output.stdout, b"true\n");
}

#[test]
fn repl_later_declarations_shadow_only_their_own_prelude_names() {
    let output = repl(
        b"x = Some(1u8)\nenum Level { None, Low }\nx\nSome(2u8)\nNone\n\
        match x { Option::None -> 0u8, Some(v) -> v }\nenum Option<a> { A(a) }\nx\n",
    );
    assert!(
        output.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(output.stdout, b"Some(1)\nSome(2)\nNone\n1\nSome(1)\n");
}

#[test]
fn repl_rejects_duplicate_functions_that_shadow_the_prelude() {
    let output = repl(b"fn box(x: u8) -> u8 { x }\nfn box(x: u8) -> u8 { 99 }\nbox(3)\n");
    assert!(String::from_utf8_lossy(&output.stderr).contains("DuplicateFunction"));
    assert_eq!(output.stdout, b"3\n");
}

#[test]
fn repl_replaces_the_active_file_only_after_a_successful_load() {
    let output = repl(
        b"mut n = 6u32\n:load examples/fib.mt\nmain()\nx = fib(n)\nn := 0\n\
          :load examples/errors/arity.mt\nx\n\
          :load examples/hello.mt\nmain()\nn\nx\n\
          :load examples/hello.mt\ngreet(false)\n",
    );
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(output.stdout, b"55\n8\ntrue\n42\n()\n6\nfalse\n");
    let errors = String::from_utf8(output.stderr).unwrap();
    assert!(
        errors.contains("examples/errors/arity.mt:2:20: error[ArityMismatch]"),
        "{errors}"
    );
    assert!(errors.contains("error[UnboundVariable]"), "{errors}");
    assert!(!errors.contains("DuplicateFunction"), "{errors}");
}

#[test]
fn repl_load_preserves_session_after_errors() {
    let output = repl(b"n = 5u32\nprint(n)\n:load examples/missing.mt\n:load examples/errors/arity.mt\n:load examples/fib.mt\nfib(n)\n");
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(output.stdout, b"5\n5\n");
    let errors = String::from_utf8(output.stderr).unwrap();
    assert!(
        errors.contains("examples/missing.mt: error[Io]"),
        "{errors}"
    );
    assert!(
        errors.contains("examples/errors/arity.mt:2:20: error[ArityMismatch]"),
        "{errors}"
    );
}

#[test]
fn repl_clear_preserves_bindings_and_exit_stops_input() {
    let output = repl(b"clear = 3u8\n  clear  \nprint(clear)\nexit\nprint(false)\n");
    assert!(output.status.success());
    assert_eq!(output.stdout, b"3\n");
    assert!(output.stderr.is_empty());
}

#[test]
fn repl_renders_errors_at_the_users_input() {
    let result = repl(
        b"fn f() -> u8 { 255u8 + 1 }\nx = true\n{\n  1u8 < 2u8 < 3u8\nmissing\nreturn\nf()\nx\n",
    );
    let errors = String::from_utf8(result.stderr).unwrap();
    assert_eq!(result.status.code(), Some(1));
    assert_eq!(result.stdout, b"true\n");
    assert!(
        errors.contains("<repl>:1:16: runtime error[Overflow]"),
        "{errors}"
    );
    assert!(errors.contains("<repl>:2:13: error[Parse]"), "{errors}");
    assert!(
        errors.contains("<repl>:2:7: note: previous operator here"),
        "{errors}"
    );
    assert!(
        errors.contains("help: use parentheses to group the operators"),
        "{errors}"
    );
    assert!(
        errors.contains("<repl>:1:1: error[UnboundVariable]"),
        "{errors}"
    );
    assert!(
        errors.contains("<repl>:1:1: error[ReturnOutsideLambda]"),
        "{errors}"
    );
}

#[test]
fn repl_retains_bindings_and_recovers_from_errors() {
    let output = repl(b"mut n = 1u8\nf = x -> x + n\nprint(n)\nn := 2\nf(n)\nmissing\nn := 255u8 + 1\nn\n:quit\nprint(false)\n");
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(output.stdout, b"1\n3\n2\n");
    let errors = String::from_utf8(output.stderr).unwrap();
    assert!(
        errors.contains("UnboundVariable") && errors.contains("Overflow"),
        "{errors}"
    );
}

#[test]
fn repl_multiline_definitions_and_expressions() {
    let result = repl(
        b"struct Point {\n x: i32,\n y: i32\n}\n\
        impl Point {\n fn sum(self) -> i32 {\n self.x + self.y\n }\n}\n\
        enum Choice {\n Yes(Point),\n No\n}\n\
        fn score(c: Choice) -> i32 {\n match c {\n Yes(p) -> p.sum()\n No -> 0\n }\n}\n\
        p = Point {\n x: 2, // } is in a comment\n y: 4\n}\n\
        score(\n Yes(p)\n)\n",
    );
    assert!(result.status.success());
    assert!(
        result.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(result.stdout, b"6\n");
}

#[test]
fn repl_rejects_bad_definitions_and_reports_unfinished_input() {
    let result = repl(
        b"fn answer() -> i32 {\n 42\n}\nfn answer() -> i32 { 0 }\nanswer()\nfn unfinished() {\n",
    );
    assert!(!result.status.success());
    let errors = String::from_utf8(result.stderr).unwrap();
    assert!(
        errors.contains("DuplicateFunction") && errors.contains("incomplete input"),
        "{errors}"
    );
    assert_eq!(result.stdout, b"42\n");
}

#[test]
fn repl_cancels_partial_input_and_keeps_session_names_in_scope() {
    let output = repl(b"n = 3i32\nprint(n)\nfn abandoned(\n:cancel\nfn main(x: i32) -> i32 {\n return x + 1\n}\nmain(n) +\n2\n");
    assert!(output.status.success());
    assert!(
        output.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(output.stdout, b"3\n6\n");
}

#[test]
fn fmt_stdin_and_check_mode() {
    use std::io::Write;

    let run_fmt = |args: &[&str], input: &[u8]| -> Output {
        let mut child = mutual()
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        child.stdin.take().unwrap().write_all(input).unwrap();
        child.wait_with_output().unwrap()
    };

    let unformatted = b"fn main() { print(1) }\n";
    let expected = b"fn main() {\n    print(1)\n}\n";

    let out = run_fmt(&["fmt"], unformatted);
    assert!(out.status.success());
    assert!(out.stderr.is_empty());
    assert_eq!(out.stdout, expected);

    let out_dash = run_fmt(&["fmt", "-"], unformatted);
    assert!(out_dash.status.success());
    assert_eq!(out_dash.stdout, expected);

    let check_fail = run_fmt(&["fmt", "--check"], unformatted);
    assert_eq!(check_fail.status.code(), Some(1));
    assert!(check_fail.stdout.is_empty());

    let check_ok = run_fmt(&["fmt", "--check"], expected);
    assert!(check_ok.status.success());
    assert!(check_ok.stdout.is_empty());
    assert!(check_ok.stderr.is_empty());
}

#[test]
fn fmt_in_place_and_syntax_error_safety() {
    let file = std::env::temp_dir().join(format!("mutual-fmt-{}.mt", std::process::id()));
    let unformatted = "struct P { x: i32 }\nfn main() { p = P { x: 1 }; print(p.x) }\n";
    fs::write(&file, unformatted).unwrap();

    // `--check` reports unformatted without modifying the file.
    let check_before = cli(&["fmt", "--check", file.to_str().unwrap()]);
    assert_eq!(check_before.status.code(), Some(1));
    assert_eq!(fs::read_to_string(&file).unwrap(), unformatted);

    // `fmt <file>` formats in place.
    let formatted_run = cli(&["fmt", file.to_str().unwrap()]);
    assert!(formatted_run.status.success());
    assert!(formatted_run.stdout.is_empty());
    assert!(formatted_run.stderr.is_empty());

    // `--check` now passes.
    let check_after = cli(&["fmt", "--check", file.to_str().unwrap()]);
    assert!(check_after.status.success());
    assert_eq!(
        fs::read_to_string(&file).unwrap(),
        "struct P {\n    x: i32,\n}\n\nfn main() {\n    p = P { x: 1 }\n    print(p.x)\n}\n"
    );

    // A file with a syntax error fails and is left untouched.
    let broken = "fn broken( {\n";
    fs::write(&file, broken).unwrap();
    let err_run = cli(&["fmt", file.to_str().unwrap()]);
    assert_eq!(err_run.status.code(), Some(1));
    assert!(!err_run.stderr.is_empty());
    assert_eq!(fs::read_to_string(&file).unwrap(), broken);

    fs::remove_file(&file).unwrap();
}
