use std::{
    fs,
    path::Path,
    process::{Command, Output},
};

fn cli(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_mutual"))
        .args(args)
        .current_dir(Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap())
        .output()
        .unwrap()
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
        "parity",
        "errors/overflow",
        "errors/ambiguous",
        "errors/arity",
    ] {
        let path = format!("examples/{name}.mt");
        let o = cli(&["run", &path]);
        let code = if name == "errors/overflow" {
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
            .join(path)
            .with_extension(if code == 0 { "out" } else { "err" });
        let (actual, empty) = if code == 0 {
            (o.stdout, o.stderr)
        } else {
            (o.stderr, o.stdout)
        };
        assert!(empty.is_empty());
        assert_eq!(actual, fs::read(fixture).unwrap(), "{name}");
    }
}

#[test]
fn parse_help() {
    let file = std::env::temp_dir().join(format!("mutual-help-{}.mt", std::process::id()));
    fs::write(&file, "fn f()\n{}").unwrap();
    let o = cli(&["check", file.to_str().unwrap()]);
    fs::remove_file(file).unwrap();
    assert_eq!(o.status.code(), Some(1));
    assert!(String::from_utf8(o.stderr).unwrap().lines().any(
        |line| line == "help: move `{` onto the `fn` line or wrap the statement in a function"
    ));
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

/// Runs the CLI with its stdout on a pseudo-terminal and returns the first line it shows.
#[cfg(unix)]
fn first_terminal_line(src: &str) -> Option<String> {
    use std::{
        ffi::{c_char, CStr},
        fs::{File, OpenOptions},
        io::{BufRead, BufReader},
        os::fd::FromRawFd,
        process::Stdio,
        sync::mpsc,
        thread,
        time::Duration,
    };
    extern "C" {
        fn posix_openpt(flags: i32) -> i32;
        fn grantpt(fd: i32) -> i32;
        fn unlockpt(fd: i32) -> i32;
        fn ptsname(fd: i32) -> *mut c_char;
    }
    const O_RDWR: i32 = 2;

    let file = std::env::temp_dir().join(format!("mutual-tty-{}.mt", std::process::id()));
    fs::write(&file, src).unwrap();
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
    let mut child = Command::new(env!("CARGO_BIN_EXE_mutual"))
        .args(["run", file.to_str().unwrap()])
        .stdin(Stdio::null())
        .stdout(terminal)
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        let mut line = String::new();
        let _ = BufReader::new(controller).read_line(&mut line);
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
    let line = first_terminal_line("fn main() { print(true); loop {} }");
    assert_eq!(line.as_deref().map(str::trim_end), Some("true"));
}
