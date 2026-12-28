use mutual::{check, eval, eval::RuntimeKind::*};

#[test]
fn arithmetic_traps() {
    for (expr, kind) in [
        ("127i8 + 1", Overflow),
        ("1i8 / 0", DivisionByZero),
        ("-128i8 / -1", Overflow),
        ("1u8 << 8", InvalidShift),
    ] {
        let src = format!("fn main() {{ print({expr}) }}");
        let err = eval(&check(&src).unwrap(), &mut Vec::new()).unwrap_err();
        assert_eq!((err.kind, &src[err.span.start..err.span.end]), (kind, expr));
    }
}

#[test]
fn boundary_values_and_control_flow() {
    let src = "fn main() -> i8 {
        mut x = 127i8
        f = () -> x
        x := 0
        loop { x := x + 1; if x < 3 { continue }; break }
        print(x)
        print(f() +% 1)
        print(-128i8 -| 1)
        print(127i8 +| 1)
        print(127i8 *% 2)
        if true { return f() }
        0
    }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"3\n-128\n-128\n127\n-2\n127\n");
}

#[test]
fn stack_limit() {
    let src =
        "fn f(n: i32) -> i32 { if n == 0 { 0 } else { f(n - 1) } }\nfn main() -> i32 { f(100000) }";
    assert_eq!(
        eval(&check(src).unwrap(), &mut Vec::new())
            .unwrap_err()
            .kind,
        StackOverflow
    );
}
