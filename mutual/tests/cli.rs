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
