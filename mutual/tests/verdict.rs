use infer::ErrorKind::NonCopyField;
use mutual::{check, eval, DiagnosticKind};

macro_rules! pair {
    ($case:ident, $accept:expr => $output:literal, $reject:expr => $kind:expr, $message:literal) => {
        #[test]
        fn $case() {
            let mut out = Vec::new();
            eval(&check($accept).unwrap(), &mut out).unwrap();
            assert_eq!(out, $output.as_bytes());
            let errors = check($reject).unwrap_err();
            assert!(
                errors
                    .iter()
                    .any(|d| d.kind == $kind && d.message.contains($message)),
                "{errors:?}"
            );
        }
    };
}

pair!(copy_record,
    "copy struct P { x: i32 }
     fn main() { p = P { x: 3 }; f = () -> p; print(f()); print(p) }" => "P { x: 3 }\nP { x: 3 }\n",
    "copy struct Q { b: Box<i32> }" => DiagnosticKind::Type(NonCopyField), "Copy fields");

pair!(quantified_capture,
    "fn get(p: forall a. (a -> a, u8)) -> u8 { f = () -> p.1; f() }
     fn main() { print(get((x -> x, 7u8))) }" => "7\n",
    "fn main() { b = box(1i32); f = () -> b }" => DiagnosticKind::Ownership, "Copy");

pair!(deferred_capture,
    "fn main() { t = x -> y -> x; print(t(1i32)(true)) }" => "1\n",
    "fn main() { t = x -> y -> x; print(t(box(1i32))(true)) }" => DiagnosticKind::Ownership, "Copy");

use DiagnosticKind::Ownership;

macro_rules! records {
    ($body:literal) => {
        concat!(
            "struct P { x: u8 }
                 struct Pair { a: P, b: P }
                 fn mk() -> P { P { x: 3 } }
                 fn show(p: P) { print(p.x) }
                 fn consume(p, q: P) { show(p); show(q) }
                 fn main() { ",
            $body,
            " }"
        )
    };
}

pair!(definite_initialization,
    "fn main() -> u8 { mut x: u8; x := 1; x }" => "1\n",
    "fn main() -> u8 { mut x: u8; x }" => Ownership, "uninitialized");

pair!(call_arguments,
    records!("p = mk(); q = mk(); consume(p, q)") => "3\n3\n",
    records!("p = mk(); consume(p, p)") => Ownership, "moved");

pair!(restore_local,
    records!("mut p = mk(); q = p; p := mk(); show(p)") => "3\n",
    records!("p = mk(); q = p; show(p)") => Ownership, "moved");

pair!(branch_moves,
    records!("p = mk(); if true { show(p) } else { show(p) }") => "3\n",
    records!("p = mk(); if true { show(p) }; show(p)") => Ownership, "moved");

pair!(loop_moves,
    records!("mut p = mk(); mut i = 0u8; while i < 2 { show(p); p := mk(); i := i + 1 }") => "3\n3\n",
    records!("p = mk(); loop { show(p) }") => Ownership, "moved");

pair!(partial_move,
    records!("p = Pair { a: mk(), b: mk() }; a = p.a; show(p.b)") => "3\n",
    records!("p = Pair { a: mk(), b: mk() }; a = p.a; print(p)") => Ownership, "moved");

pair!(state_machine,
    "enum C { Idle(u8) }
     fn step(c: C) -> C { match c { Idle(x) -> Idle(x + 1) } }
     fn main() { mut c = Idle(3); c := step(c); print(c) }" => "Idle(4)\n",
    "enum C { Idle(u8) }
     fn step(c: C) -> C { c }
     fn main() { mut c = Idle(3); q = step(c); print(c); c := q }" => Ownership, "moved");

pair!(print_reads,
    records!("p = mk(); print(p); show(p)") => "P { x: 3 }\n3\n",
    records!("p = mk(); f = print; f(p); show(p)") => Ownership, "moved");

pair!(guard_projection,
    include_str!("../../examples/tree.mt") => "2\n4\n7\n",
    "enum T { Leaf, Node(Box<T>, u8, Box<T>) }
     fn consume(t: Box<T>) -> bool { true }
     fn f(t: T) -> u8 { match t { Node(l, _, _) if consume(l) -> 1, _ -> 0 } }" => Ownership, "guard");

pair!(match_in_place,
    "enum T { A, B(Box<u8>) }
     fn main() { t = A; match t { A -> 0u8, _ -> 1u8 }; print(t) }" => "A\n",
    "enum T { A, B(Box<u8>) }
     fn main() { t = A; match t { B(b) -> (), _ -> () }; print(t) }" => Ownership, "moved");

pair!(restore_field,
    records!("mut p = Pair { a: mk(), b: mk() }; a = p.a; p.a := mk(); print(p)") => "Pair { a: P { x: 3 }, b: P { x: 3 } }\n",
    records!("mut p = mk(); q = p; p.x := 1") => Ownership, "moved");

pair!(discard_moves,
    records!("mut p = mk(); p; p := mk(); show(p)") => "3\n",
    records!("p = mk(); p; show(p)") => Ownership, "moved");

pair!(guard_store,
    "fn main() { mut n = 1u8; print(match n { x if x == n -> x, _ -> 0 }) }" => "1\n",
    "fn main() -> u8 { mut n = 1u8; match n { x if { n := 2; true } -> x, _ -> 0 } }" => Ownership, "guard");

pair!(constructor_field_order,
    "struct P { x: u8 }
     struct W { p: P, n: u8 }
     fn main() { p = P { x: 2 }; print(W { n: p.x, p: p }) }" => "W { p: P { x: 2 }, n: 2 }\n",
    "struct P { x: u8 }
     struct W { p: P, n: u8 }
     fn main() { p = P { x: 2 }; print(W { p: p, n: p.x }) }" => Ownership, "moved");

pair!(lambda_initialization,
    "fn main() { f = () -> { mut x: u8; x := 3; x }; print(f()) }" => "3\n",
    "fn main() { f = () -> { mut x: u8; x } }" => Ownership, "uninitialized");

pair!(initialized_capture,
    "fn main() { mut x: u8; x := 3; f = () -> x; print(f()) }" => "3\n",
    "fn main() { mut x: u8; f = () -> x; x := 3 }" => Ownership, "uninitialized");

pair!(comparison_snapshot,
    "fn same<a: Ord>(x: a) -> bool { x == { print(x); x } }
     fn main() { print(same(3u8)) }" => "3\ntrue\n",
    "fn same<a: Ord>(x: a) -> bool { y = x; x == y }" => Ownership, "moved");

pair!(initialization_at_join,
    "fn f(b: bool) -> u8 { mut x: u8; if b { x := 1 } else { x := 2 }; x }
     fn main() { print(f(false)) }" => "2\n",
    "fn f(b: bool) -> u8 { mut x: u8; if b { x := 1 }; x }" => Ownership, "uninitialized");
