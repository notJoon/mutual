use mutual::{check, eval, eval::RuntimeKind::*};

#[test]
fn grouped_range_in_for_head() {
    let program = check("fn main() { for i in (0..2) { print(i) } }").unwrap();
    let mut out = Vec::new();
    eval(&program, &mut out).unwrap();
    assert_eq!(out, b"0\n1\n");
}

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
fn return_from_a_for_source_exits_before_iteration() {
    let src = "fn f(stop: bool) {
                   for x in if stop { return } else { [box(7u8)] } { print(unbox(x)) }
                   print(9u8)
               }
               fn main() { f(true); f(false) }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"7\n9\n");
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
    assert_eq!(err.message, "use of `u` before it is assigned");
    assert_eq!(
        (err.kind, &src[err.span.unwrap()]),
        (mutual::DiagnosticKind::Ownership, "u")
    );
}

#[test]
fn argument_annotation_can_determine_the_reborrowed_view_type() {
    let src = "fn read(r: &i32) { print(*r) }
        fn main() {
            f = r -> { read((r : &mut i32)); read(r) }
            mut n = 1i32
            f(&mut n)
        }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"1\n1\n");
}

#[test]
fn annotated_polymorphic_fields_and_iterators_use_the_instantiated_grade() {
    // `value` stores `a`, so the grade of `M<a>` depends on its argument.
    let src = "copy struct M<a> { flag: bool, value: Option<a> }
        struct H { x: for<a> M<a> }
        fn take(x: M<bool>) { print(x.flag) }
        fn f(h: H, xs: for<a> [M<a>; 1]) {
            take((h.x : for<a> M<a>))
            take(h.x)
            for x in (xs : for<a> [M<a>; 1]) { take(x) }
        }
        fn main() {
            f(H { x: M { flag: true, value: None } }, [M { flag: false, value: None }])
        }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"true\ntrue\nfalse\n");
}

#[test]
fn uninitialized_field_read_points_at_the_base_variable() {
    let src = "fn main() -> i32 { mut u: (i32, i32); (u : (i32, i32)).0 }";
    let err = check(src).unwrap_err().remove(0);
    assert_eq!(err.message, "use of `u` before it is assigned");
    assert_eq!(
        (err.kind, &src[err.span.unwrap()]),
        (mutual::DiagnosticKind::Ownership, "u")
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
fn annotated_index_remains_a_place_in_match() {
    let src = "fn main() {
                   a = [(box(7u8), true)]
                   match (a[0] : (Box<u8>, bool)) { (_, flag) -> print(flag) }
                   match (a[0] : (Box<u8>, bool)).0 { _ -> () }
                   [(b, _)] = a
                   print(unbox(b))
               }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"true\n7\n");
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

#[test]
fn array_bounds_traps_at_the_index() {
    for (stmt, index) in [
        ("print(a[2])", "2"),
        ("a[1 + 2] := 0", "1 + 2"),
        ("r = &mut a[-1i32]; *r := 1", "-1i32"),
        ("r = &a[2]; print(*r)", "2"),
        ("print(a[-1])", "-1"),
    ] {
        let src = format!("fn main() {{ mut a = [0u8; 2]; {stmt} }}");
        let err = eval(&check(&src).unwrap(), &mut Vec::new()).unwrap_err();
        assert_eq!(
            (err.kind, &src[err.span.unwrap()]),
            (mutual::DiagnosticKind::Runtime(IndexOutOfBounds), index)
        );
    }
}

#[test]
fn reborrow_and_refill_a_nested_index() {
    let src = "fn main() {
        mut p = (([box(3u8), box(4u8)], 0u8), false)
        r = &mut p.0.0[1]
        s = &mut *r
        v = *s
        *s := box(unbox(v) + 1)
        print(p)
    }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"(([3, 5], 0), false)\n");
}

#[test]
fn shadowed_len_and_print_call_the_resolved_function() {
    let src = "fn len(n: u8) -> u8 { n + 2 }
        fn main() {
            emit = print
            print = (n: u8) -> n + 1
            emit(print(len(1u8)))
        }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"4\n");
}

#[test]
fn loops_over_borrowed_arrays_with_inferred_extent() {
    for body in [
        "for x in &a { print(*x) }",
        "mut b = a; for x in &mut b { *x := *x + 1u8 }; print(b[0] - 1); print(b[1] - 1)",
    ] {
        for call in [
            format!("f = a -> {{ {body} }}; f([1u8, 2])"),
            format!("apply = (f, a) -> f(a); apply(a -> {{ {body} }}, [1u8, 2])"),
            format!("apply = (a, f) -> f(a); apply([1u8, 2], a -> {{ {body} }})"),
        ] {
            let src = format!("fn main() {{ {call} }}");
            let mut out = Vec::new();
            eval(&check(&src).unwrap(), &mut out).unwrap();
            assert_eq!(out, b"1\n2\n");
        }
    }
}

#[test]
fn shared_reborrows_preserve_the_inferred_receiver_and_caller_modes() {
    let src = "struct P { n: u8 }
        impl P { fn get(&self) -> u8 { self.n } }
        fn read(p: &P) { print(p.n) }
        fn main() {
            g = p -> { read(p); print(p.get()); print(p.n) }
            mut x = P { n: 1 }
            g(&mut x)
            g(&x)
            set = p -> { read(p); *p := P { n: 2 } }
            set(&mut x)
            print(x.n)
        }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"1\n1\n1\n1\n1\n1\n1\n2\n");
}

#[test]
fn unknown_argument_and_parameter_keep_their_own_reborrow_modes() {
    let src = "fn read(p: &u8) { print(*p) }
        fn inc(p: &mut u8) { *p := *p + 1 }
        fn main() {
            f = (r, k) -> { k(r); inc(r) }
            mut n = 1u8
            f(&mut n, read)
            print(n)
        }";
    let mut out = Vec::new();
    eval(&check(src).unwrap(), &mut out).unwrap();
    assert_eq!(out, b"1\n2\n");
}
