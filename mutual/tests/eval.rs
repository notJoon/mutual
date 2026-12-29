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
        assert_eq!(
            (err.kind, &src[err.span.unwrap()]),
            (mutual::DiagnosticKind::Runtime(kind), expr)
        );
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
        mutual::DiagnosticKind::Runtime(StackOverflow)
    );
}

#[test]
fn returning_from_an_initializer_or_store_exits_the_function() {
    for src in [
        "fn main() -> u8 { x = { return 1 }; }",
        "fn main() -> u8 { x = 3u8 + { return 1 }; }",
        "fn main() -> u8 { print({ return 1 }); }",
        "fn main() -> u8 { mut x: u8; { x := { return 1 }; }; }",
    ] {
        let mut out = Vec::new();
        eval(&check(src).unwrap(), &mut out).unwrap();
        assert_eq!(out, b"1\n");
    }
    assert!(check("fn main() -> u8 { x = false && { return 1 }; }").is_err());
    assert!(check("fn main(b: bool) -> u8 { x = { if b { return 1 }; }; }").is_err());
}

#[test]
fn builtin_print_runs_in_the_last_guest_frame() {
    let src = "fn f(n: u32) { if n == 0 { print(1u8) } else { f(n - 1) } }
               fn main() { f(9998) }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"1\n");
}

#[test]
fn while_condition_handles_its_own_loop_control() {
    for src in [
        "fn main() -> bool { loop { while { break } {}; return true }; false }",
        "fn main() -> bool { mut n = 0u8; while { n := n + 1; if n == 1 { continue }; break } {}; n == 2 }",
    ] {
        let mut out = Vec::new();
        eval(&check(src).unwrap(), &mut out).unwrap();
        assert_eq!(out, b"true\n");
    }
}

#[test]
fn grouped_binding_introduces_a_local() {
    let program = check("fn main() { (x) = true; print(x) }").unwrap();
    let mut out = Vec::new();
    eval(&program, &mut out).unwrap();
    assert_eq!(out, b"true\n");
}

#[test]
fn register_reads_keep_evaluation_order() {
    for (src, expected) in [
        (
            "fn main() -> i32 { mut x = 1i32; x + { x := 5; 1 } }",
            "2\n",
        ),
        (
            "fn f(n: i32) -> i32 { n * 2 }\nfn main() -> i32 { mut x = 3i32; x := f(x) + x; x }",
            "9\n",
        ),
        (
            "fn t() -> bool { true }\nfn main() -> bool { mut ok = false; ok := t() && ok; ok }",
            "false\n",
        ),
        (
            "fn main() -> i32 { mut x = 1i32; f = (y -> y + x); x := 10; f(1) }",
            "2\n",
        ),
    ] {
        let mut out = Vec::new();
        eval(&check(src).unwrap(), &mut out).unwrap();
        assert_eq!(String::from_utf8(out).unwrap(), expected, "{src}");
    }
}

#[test]
fn uninitialized_read_through_annotation_reports_the_local() {
    let src = "fn main() -> i32 { mut u: i32; 1 + (u : i32) }";
    let err = check(src).unwrap_err().remove(0);
    assert_eq!(err.message, "read of an uninitialized local");
    assert_eq!(
        (err.kind, &src[err.span.unwrap()]),
        (mutual::DiagnosticKind::Ownership, "u")
    );
}

#[test]
fn uninitialized_field_read_reports_the_annotated_base() {
    let src = "fn main() -> i32 { mut u: (i32, i32); (u : (i32, i32)).0 }";
    let err = check(src).unwrap_err().remove(0);
    assert_eq!(err.message, "read of an uninitialized local");
    assert_eq!(
        (err.kind, &src[err.span.unwrap()]),
        (mutual::DiagnosticKind::Ownership, "(u : (i32, i32))")
    );
}

#[test]
fn box_builtins_work_in_the_last_guest_frame() {
    let src = "fn f(n: u32) { if n == 0 { print(unbox(box(true))) } else { f(n - 1) } }
               fn main() { f(9998) }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"true\n");
}

#[test]
fn deeply_nested_data_prints_and_drops_on_a_bounded_host_stack() {
    let src = "enum List { End, Link(Box<List>) }
               fn main() {
                   mut list = End
                   mut n = 0u32
                   while n < 20000 { list := Link(box(list)); n := n + 1 }
                   print(list)
               }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(
        out,
        format!("{}End{}\n", "Link(".repeat(20000), ")".repeat(20000)).as_bytes()
    );
}

#[test]
fn parameters_shadow_variants_in_expressions_and_calls() {
    let src = "enum E { X, F(bool) }
               fn show(X: bool, F: bool -> bool) { print(X); print(F(false)) }
               fn main() { show(true, x -> x) }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"true\nfalse\n");
}

#[test]
fn call_function_in_tuple_field() {
    let src = "fn main() { t = ((x: bool) -> x, false); print(t.0(true)) }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"true\n");
}

#[test]
fn break_preserves_a_nested_field_store() {
    let src = "struct Point { x: i32 }
               struct Pair { first: Point, second: Point }
               fn main() -> i32 {
                   mut p = Pair { first: Point { x: 1 }, second: Point { x: 4 } }
                   loop { p.first.x := p.second.x + 3; break }
                   p.first.x
               }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"7\n");
}

#[test]
fn failed_guard_binds_the_original_field_in_the_next_arm() {
    let src = "fn main() -> i32 {
                   pair = ((3i32, 4i32), false)
                   match pair.0 {
                       (x, _) if x == pair.0.1 -> 0,
                       (x, y) -> x + y
                   }
               }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"7\n");
}
