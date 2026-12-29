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

use infer::ErrorKind::{
    DuplicateField, LinearField, LinearTypeArgument, MissingField, NonExhaustive,
};

macro_rules! tx {
    ($program:expr) => {
        concat!("linear struct Tx { id: u32 }\n", $program)
    };
}

pair!(record_binding,
    "struct P { x: i32, y: bool }
     fn main() { p = P { x: 4, y: true }; P { y, x } = p; print(x); print(y) }" => "4\ntrue\n",
    "struct P { x: i32, y: bool }
     fn main() { P { x } = P { x: 4, y: true } }" => DiagnosticKind::Type(MissingField), "missing field");

pair!(record_arm,
    "struct P { x: i32, y: bool }
     fn f(p: P) -> i32 { match p { P { y: true, x: n } -> n, P { x, y: false } -> 0 } }
     fn main() { print(f(P { x: 7, y: true })) }" => "7\n",
    "struct P { x: i32, y: bool }
     fn f(p: P) -> i32 { match p { P { x, x: n } -> n } }" => DiagnosticKind::Type(DuplicateField), "duplicate field");

pair!(nested_record_coverage,
    tx!("linear struct W { t: Tx }
         fn main() { W { t: Tx { id } } = W { t: Tx { id: 3 } }; print(id) }") => "3\n",
    "struct P { b: bool }
     fn f(p: P) -> bool { match p { P { b: false } -> false } }" => DiagnosticKind::Type(NonExhaustive), "P { b: true }");

pair!(linear_field,
    tx!("linear struct W { t: Tx }
         fn main() { W { t } = W { t: Tx { id: 3 } }; Tx { id } = t; print(id) }") => "3\n",
    tx!("struct W { t: Tx }") => DiagnosticKind::Type(LinearField), "linear declaration");

pair!(linear_constructor_argument,
    tx!("enum R<a> { Ok(()), Err(a) }
         fn consume(r: R<Tx>) { match r { Err(Tx { id }) -> print(id), Ok(()) -> () } }
         fn main() { consume(Err(Tx { id: 4 })) }") => "4\n",
    tx!("fn id<a>(x: a) -> a { x }
         fn main() { id(Tx { id: 1 }) }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(linear_builtins,
    tx!("fn main() { b = box(Tx { id: 5 }); t = unbox(b); print(t); Tx { id } = t; print(id) }") => "Tx { id: 5 }\n5\n",
    tx!("fn main() { f = print; f(Tx { id: 5 }) }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(copy_linear_field,
    tx!("linear enum Wrap { V(Tx) }
         fn main() { V(Tx { id }) = V(Tx { id: 7 }); print(id) }") => "7\n",
    tx!("copy struct C { t: Tx }") => DiagnosticKind::Type(NonCopyField), "Copy fields");

pair!(quantified_linear_field,
    tx!("linear struct W { f: forall a. a -> Tx }
         fn main() { W { f } = W { f: x -> Tx { id: 9 } }; Tx { id } = f(true); print(id) }") => "9\n",
    tx!("struct W { f: forall a. a -> Tx }") => DiagnosticKind::Type(LinearField), "linear declaration");

pair!(linear_method_argument,
    "struct W<a> { t: a }
     impl W<a> { fn get(self) -> a { self.t } }
     fn main() { print(W { t: true }.get()) }" => "true\n",
    tx!("struct W<a> { t: a }
         impl W<a> { fn get(self) -> a { self.t } }
         fn main() { W { t: Tx { id: 1 } }.get() }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(shadowed_print,
    tx!("fn main() { print = (t: Tx) -> { Tx { id } = t }; print(Tx { id: 1 }) }") => "",
    tx!("fn main() { print = print; print(Tx { id: 1 }) }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(deferred_structural_bound,
    "struct W<a> { v: a }
     fn id<a>(x: a) -> a { x }
     fn main() { f = x -> id((W { v: box(x) },)); (W { v },) = f(true); print(unbox(v)) }" => "true\n",
    tx!("struct W<a> { v: a }
         fn id<a>(x: a) -> a { x }
         fn main() { f = x -> id((W { v: box(x) },)); f(Tx { id: 1 }) }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(rankn_usage_bound,
    "fn run(f: forall a. a -> a) -> bool { f(true) }
     fn main() { print(run(x -> x)) }" => "true\n",
    tx!("fn run(f: forall a. a -> a) -> Tx { f(Tx { id: 1 }) }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(linear_transaction,
    include_str!("linear/transaction-ok.mt") => "7\n7\n",
    include_str!("linear/transaction-bad.mt") => Ownership, "dropped");

pair!(linear_overwrite,
    include_str!("linear/overwrite-ok.mt") => "7\n7\n",
    include_str!("linear/overwrite-bad.mt") => Ownership, "dropped");

pair!(linear_field_move,
    include_str!("linear/field-ok.mt") => "3\n",
    include_str!("linear/field-bad.mt") => Ownership, "cannot move a field");

pair!(linear_some,
    include_str!("linear/some-ok.mt") => "7\n",
    include_str!("linear/some-bad.mt") => Ownership, "dropped");

macro_rules! transaction {
    ($body:literal) => {
        tx!(concat!(
            "fn begin() -> Tx { Tx { id: 3 } }
                     fn rollback(t: Tx) { Tx { id } = t; print(id) }\n",
            $body
        ))
    };
}

pair!(linear_expression,
    transaction!("fn main() { rollback(begin()) }") => "3\n",
    transaction!("fn main() { begin(); }") => Ownership, "dropped");

pair!(linear_name,
    transaction!("fn main() { rollback(begin()) }") => "3\n",
    transaction!("fn main() { t = begin(); t; }") => Ownership, "dropped");

pair!(linear_wildcard,
    transaction!("fn main() { (t, n) = (begin(), 1u8); rollback(t); print(n) }") => "3\n1\n",
    transaction!("fn main() { (_, n) = (begin(), 1u8) }") => Ownership, "dropped");

pair!(linear_break,
    transaction!("fn main() { loop { t = begin(); rollback(t); break } }") => "3\n",
    transaction!("fn main() { loop { t = begin(); break } }") => Ownership, "dropped");

pair!(linear_infinite,
    transaction!("fn spin() { t = begin(); loop {} }\nfn main() { print(true) }") => "true\n",
    transaction!("fn f(t: Tx) {}") => Ownership, "dropped");

pair!(linear_continue,
    transaction!("fn main() { print(true) }") => "true\n",
    transaction!("fn f() { loop { t = begin(); continue } }") => Ownership, "dropped");

pair!(linear_return,
    transaction!("fn main() { rollback(begin()) }") => "3\n",
    transaction!("fn f(t: Tx) { return }") => Ownership, "dropped");

pair!(linear_projected_store,
    transaction!("fn main() { mut x = (begin(), true); x.1 := false; (t, _) = x; rollback(t) }") => "3\n",
    transaction!("fn main() { mut x = (begin(), true); x.0 := begin(); (t, _) = x; rollback(t) }") => Ownership, "dropped");

pair!(linear_conditional_store,
    transaction!("fn main() { mut t: Tx; t := begin(); rollback(t) }") => "3\n",
    transaction!("fn f(k: bool) { mut t: Tx; if k { t := begin() }; t := begin(); rollback(t) }") => Ownership, "dropped");

pair!(linear_argument,
    transaction!("fn main() { t = begin(); print(t); rollback(t) }") => "Tx { id: 3 }\n3\n",
    transaction!("fn main() { t = begin(); f = print; f(t) }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(generic_fixed_linear_field,
    tx!("struct W<a> { item: a, t: Tx }
         fn main() { W { item, t: Tx { id } } = W { item: true, t: Tx { id: 3 } }; print(id) }") => "3\n",
    tx!("struct Outer<a> { inner: W<a> }
         struct W<a> { item: a, t: Tx }
         fn f(x: Outer<bool>) {}") => Ownership, "dropped");

pair!(linear_fail,
    tx!("enum Never {}
         fn impossible(t: Tx, n: Never) { match n {} }
         fn main() { print(true) }") => "true\n",
    tx!("fn possible(t: Tx) {}") => Ownership, "dropped");

#[test]
fn linear_diagnostics_locate_the_discard_and_parameter() {
    let src = tx!("fn f(t: Tx) { (_, n) = (t, 1u8) }");
    let d = check(src).unwrap_err().remove(0);
    assert_eq!(&src[d.span.unwrap()], "_");
    assert_eq!(&src[d.related.unwrap().0], "(t, 1u8)");

    let src = tx!("fn id<a>(v: a) -> a { v }\nfn f(t: Tx) -> Tx { id(t) }");
    let d = check(src).unwrap_err().remove(0);
    assert_eq!(d.kind, DiagnosticKind::Type(LinearTypeArgument));
    assert_eq!(&src[d.related.unwrap().0], "a");
}
