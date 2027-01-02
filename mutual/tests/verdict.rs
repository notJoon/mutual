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
    "fn get(p: for<a> (a -> a, u8)) -> u8 { f = () -> p.1; f() }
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
    "fn main() -> u8 { mut x: u8; x }" => Ownership, "before it is assigned");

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
    "fn main() { f = () -> { mut x: u8; x } }" => Ownership, "before it is assigned");

pair!(initialized_capture,
    "fn main() { mut x: u8; x := 3; f = () -> x; print(f()) }" => "3\n",
    "fn main() { mut x: u8; f = () -> x; x := 3 }" => Ownership, "before it is assigned");

pair!(comparison_snapshot,
    "fn same<a: Ord>(x: a) -> bool { x == { print(x); x } }
     fn main() { print(same(3u8)) }" => "3\ntrue\n",
    "fn same<a: Ord>(x: a) -> bool { y = x; x == y }" => Ownership, "moved");

pair!(initialization_at_join,
    "fn f(b: bool) -> u8 { mut x: u8; if b { x := 1 } else { x := 2 }; x }
     fn main() { print(f(false)) }" => "2\n",
    "fn f(b: bool) -> u8 { mut x: u8; if b { x := 1 }; x }" => Ownership, "before it is assigned");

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
    tx!("linear struct W { f: for<a> a -> Tx }
         fn main() { W { f } = W { f: x -> Tx { id: 9 } }; Tx { id } = f(true); print(id) }") => "9\n",
    tx!("struct W { f: for<a> a -> Tx }") => DiagnosticKind::Type(LinearField), "linear declaration");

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
    "fn run(f: for<a> a -> a) -> bool { f(true) }
     fn main() { print(run(x -> x)) }" => "true\n",
    tx!("fn run(f: for<a> a -> a) -> Tx { f(Tx { id: 1 }) }") => DiagnosticKind::Type(LinearTypeArgument), "function type parameter");

pair!(linear_transaction,
    include_str!("linear/transaction-ok.mt") => "7\n7\n",
    include_str!("linear/transaction-bad.mt") => Ownership, "dropped");

pair!(linear_overwrite,
    include_str!("linear/overwrite-ok.mt") => "7\n7\n",
    include_str!("linear/overwrite-bad.mt") => Ownership, "dropped");

pair!(linear_field_move,
    include_str!("linear/field-ok.mt") => "3\n",
    include_str!("linear/field-bad.mt") => Ownership, "out of linear value `t`");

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

pair!(linear_panic,
    transaction!("fn f(t: Tx, c: bool) { match c { true -> rollback(t), false -> panic() } }
                  fn main() { f(begin(), true) }") => "3\n",
    transaction!("fn f(t: Tx, c: bool) { match c { true -> rollback(t), false -> () } }") => Ownership, "dropped");

pair!(initialization_after_panic_branch,
    "fn f(c: bool) { mut x: i32; if c { x := 1 } else { panic() }; print(x) }
     fn main() { f(true) }" => "1\n",
    "fn f(c: bool) { panic = () -> (); mut x: i32; if c { x := 1 } else { panic() }; print(x) }" => Ownership, "before it is assigned");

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
    assert_eq!(&src[d.notes[0].0], "(t, 1u8)");

    let src = tx!("fn id<a>(v: a) -> a { v }\nfn f(t: Tx) -> Tx { id(t) }");
    let d = check(src).unwrap_err().remove(0);
    assert_eq!(d.kind, DiagnosticKind::Type(LinearTypeArgument));
    assert_eq!(&src[d.notes[0].0], "a");
}

use infer::ErrorKind::{InvalidView, Mismatch, NotMutable, UnknownReceiver};
use DiagnosticKind::Type;

pair!(shared_field,
    "struct P { x: i32 }
     fn get(p: &P) -> i32 { p.x }
     fn main() { p = P { x: 3 }; print(get(&p)) }" => "3\n",
    "struct P { x: i32 }
     fn bad(p: &P) { p.x := 1 }" => Type(NotMutable), "shared view");

pair!(mutable_field,
    "copy struct P { x: i32 }
     fn set(p: &mut P) { p.x := 5 }
     fn main() { mut p = P { x: 1 }; q = p; set(&mut p); print(p); print(q) }" => "P { x: 5 }\nP { x: 1 }\n",
    "struct P { x: i32 }
     fn set(p: &mut P) { p.x := 5 }
     fn main() { p = P { x: 1 }; set(&mut p) }" => Type(NotMutable), "not declared `mut`");

pair!(scalar_deref,
    "fn inc(n: &mut i32) { *n := *n + 1 }
     fn main() { mut n = 4i32; inc(&mut n); print(n) }" => "5\n",
    "fn main() { f = r -> *r + 1i32 }" => Type(UnknownReceiver), "not known here");

pair!(view_methods,
    "struct P { x: i32 }
     impl P { fn set(&mut self) { self.x := 7 }
     fn get(&self) -> i32 { self.x } }
     fn main() { mut p = P { x: 1 }; p.set(); r = &mut p; r.set(); print(r.get()) }" => "7\n",
    "struct P {}
     impl P { fn set(&mut self) {} }
     fn main() { p = P {}; p.set() }" => Type(NotMutable), "not declared `mut`");

pair!(reborrow_argument,
    "struct P { x: i32 }
     fn g(r: &mut P) { r.x := r.x + 1 }
     fn show(r: &P) { print(r) }
     fn f(r: &mut P) { g(r); g(r); show(r); g(r) }
     fn main() { mut p = P { x: 0 }; f(&mut p); print(p.x) }" => "P { x: 2 }\n3\n",
    "fn id<a>(x: a) -> a { x }
     fn main() { p = true; id(&p) }" => Type(InvalidView), "view");

pair!(view_tuple,
    "fn pair(a,b: &i32) -> (&i32,&i32) { (&*a,&*b) }
     fn main() { a = 1i32; b = 2i32; t = pair(&a,&b); print(t); print(*(t.1)) }" => "(1, 2)\n2\n",
    "struct S { r: &i32 }" => Type(InvalidView), "view");

pair!(print_view,
    "fn main() { mut n = 3i32; r = &mut n; f = print; f(r); f(r); print(r); *r := 4; print((r,)) }" => "3\n3\n3\n(4,)\n",
    "fn bad(x: Box<&i32>) {}" => Type(InvalidView), "view");

pair!(view_capture,
    "fn main() { n = 4i32; f = () -> n; print(f()) }" => "4\n",
    "fn bad(r: &i32) { f = () -> *r }" => Ownership, "view");

pair!(copy_through_view,
    "copy struct P { x: i32 }
     impl P { fn get(self) -> i32 { self.x } }
     fn main() { p = P { x: 4 }; r = &p; print(r.get()) }" => "4\n",
    "struct P {}
     impl P { fn take(self) {} }
     fn bad(r: &P) { r.take() }" => Type(Mismatch), "incompatible");

pair!(projected_reborrow,
    "struct P { x: i32 }
     fn get(r: &mut P) -> &mut i32 { &mut r.x }
     fn main() { mut p = P { x: 4 }; t = (get(&mut p),); *(t.0) := 8; print(p) }" => "P { x: 8 }\n",
    "fn bad(r: &mut Box<i32>) -> Box<i32> { *r }" => Ownership, "is not put back");

pair!(inferred_reborrow_mode,
    "fn main() { mut a = 1i32; b = 2i32; r = &mut a; s = &b;
        left = (x,y) -> if true {x} else {y}; right = (x,y) -> if true {x} else {y};
        print(left(r,s)); print(right(s,r)); *r := 3 }" => "1\n2\n",
    "fn bad(r: &mut i32) -> &i32 { r }" => Type(Mismatch), "incompatible");

pair!(inferred_view_argument,
    "fn inc(n: &mut i32) { *n := *n + 1 }
     fn main() { twice = x -> { inc(x); inc(x) }; mut n = 3i32; twice(&mut n); print(n) }" => "5\n",
    "fn main() { take = x -> () -> x; a = 1i32; f = take((&a,)) }" => Ownership, "view");

pair!(read_returned_view,
    "fn get(r: &Box<i32>) -> &Box<i32> { r }
     fn main() { b = box(4i32); print(*get(&b)); print(b) }" => "4\n4\n",
    "fn bad(r: &Box<i32>) -> Box<i32> { *r }" => Ownership, "out of a shared view");

pair!(explicit_view_operand,
    "fn plus(r: &i32) -> i32 { *r + 1 }
     fn main() { n = 5i32; print(plus(&n)) }" => "6\n",
    "fn bad(r: &i32) -> i32 { r + 1 }" => Type(Mismatch), "incompatible");

pair!(tuple_field_view,
    "fn pick(t: &(i32,i32)) -> &i32 { &t.1 }
     fn main() { t = (2i32,3i32); print(pick(&t)) }" => "3\n",
    "fn bad(p: &(&mut i32,)) { *(p.0) := 1 }" => Type(NotMutable), "shared view of type `&(&mut i32,)`");

pair!(boxed_view_free,
    "fn main() { n = 1i32; p = box(n); print(p) }" => "1\n",
    "fn main() { n = 1i32; b = box((&n,)) }" => Type(InvalidView), "view");

pair!(affine_view_binding,
    "fn main() { mut n = 3i32; r = &mut n; s = r; *s := 5; print(n) }" => "5\n",
    "fn main() { mut n = 3i32; r = &mut n; s = r; print(r) }" => Ownership, "moved");

pair!(contextual_reborrow,
    "fn main() { mut n = 5i32; r = &mut n; apply = (x,f) -> f(x); print(apply(r,y -> *y)); *r := 6 }" => "5\n",
    "fn f(g: &i32 -> i32) {}\nfn bad(g: &mut i32 -> i32) { f(g) }" => Type(Mismatch), "incompatible");

pair!(borrow_document,
    include_str!("borrow/document-ok.mt") => "3\n",
    include_str!("borrow/document-bad.mt") => Ownership, "borrowed");

pair!(borrow_shared,
    include_str!("borrow/shared-ok.mt") => "3\n",
    include_str!("borrow/shared-bad.mt") => Ownership, "cannot write");

pair!(borrow_last_use,
    include_str!("borrow/last-use-ok.mt") => "2\n",
    include_str!("borrow/last-use-bad.mt") => Ownership, "borrowed");

pair!(borrow_move,
    include_str!("borrow/move-ok.mt") => "1\n1\n",
    include_str!("borrow/move-bad.mt") => Ownership, "cannot move");

#[test]
fn a_call_without_a_view_source_cannot_return_a_view() {
    for src in [
        "fn never() -> &u8 { loop {} }
         fn main() { r = never(); print(*r) }",
        "fn never(p: &u8) -> &(&u8,) { loop {} }
         fn main() { n = 1u8; q = never(&n); r = q.0; print(*r) }",
    ] {
        mutual::check(src).unwrap();
    }
}

pair!(borrow_return,
    include_str!("borrow/return-ok.mt") => "1\n",
    include_str!("borrow/return-bad.mt") => Ownership, "returns a view of local `x`");

pair!(borrow_arguments,
    include_str!("borrow/arguments-ok.mt") => "(3, 3)\n",
    include_str!("borrow/arguments-bad.mt") => Ownership, "borrowed");

pair!(borrow_conn,
    include_str!("borrow/conn-ok.mt") => "Busy(3, 0)\nIdle(3)\n",
    include_str!("borrow/conn-bad.mt") => Ownership, "is not put back");

pair!(borrow_conn_box,
    include_str!("borrow/conn-box-ok.mt") => "Busy(3, 0)\nIdle(3)\n",
    include_str!("borrow/conn-box-bad.mt") => Ownership, "out of a shared view");

pair!(borrow_lexer,
    include_str!("borrow/lexer-ok.mt") => "7\n",
    include_str!("borrow/lexer-bad.mt") => Ownership, "borrowed");

pair!(borrow_linear,
    include_str!("borrow/linear-ok.mt") => "1\n2\n",
    include_str!("borrow/linear-bad.mt") => Ownership, "linear");

pair!(borrow_scope,
    include_str!("borrow/scope-ok.mt") => "1\n",
    include_str!("borrow/scope-bad.mt") => Ownership, "borrowed");

pair!(borrow_exclusive,
    include_str!("borrow/exclusive-ok.mt") => "2\n",
    include_str!("borrow/exclusive-bad.mt") => Ownership, "borrowed");

pair!(borrow_reborrow,
    include_str!("borrow/reborrow-ok.mt") => "0\n1\n",
    include_str!("borrow/reborrow-bad.mt") => Ownership, "borrowed");

pair!(borrow_branch,
    include_str!("borrow/branch-ok.mt") => "2\n1\n",
    include_str!("borrow/branch-bad.mt") => Ownership, "borrowed");

pair!(borrow_loop,
    include_str!("borrow/loop-ok.mt") => "1\n2\n",
    include_str!("borrow/loop-bad.mt") => Ownership, "borrowed");

pair!(borrow_permission,
    include_str!("borrow/permission-ok.mt") => "3\n",
    include_str!("borrow/permission-bad.mt") => Ownership, "shared view");

pair!(borrow_tuple_slots,
    "fn main() { mut a = 1u8; mut b = 2u8; t = (&mut a,&mut b); a := 3; print(*(t.1)) }" => "2\n",
    "fn main() { mut a = 1u8; mut b = 2u8; t = (&mut a,&mut b); a := 3; print(*(t.0)) }" => Ownership, "borrowed");

pair!(borrow_tuple_call_result,
    "fn both(a,b: &u8) -> (&u8,&u8) { (a,b) }
     fn main() { mut a = 1u8; b = 2u8; t = both(&a,&b); print(*(t.1)); a := 3 }" => "2\n",
    "pub fn both(a,b: &u8) -> (&u8,&u8) { (a,b) }
     fn main() { mut a = 1u8; b = 2u8; t = both(&a,&b); a := 3; print(*(t.1)) }" => Ownership, "borrowed");

pair!(borrow_nested_tuple,
    "fn main() { mut x = 3u8; mut t = (&mut x,); u = &mut t; * (u.0) := 4; print(x) }" => "4\n",
    "fn main() { mut x = 3u8; mut t = (&mut x,); u = &mut t; *(t.0) := 4; print(u) }" => Ownership, "borrowed");

pair!(borrow_tuple_escape,
    "fn f(p: &u8) -> (&u8,) { (p,) }
     fn main() { x = 3u8; print(f(&x)) }" => "(3,)\n",
    "fn f(p: &u8) -> (&u8,&u8) { x = 3u8; (p,&x) }" => Ownership, "returns a view of local `x`");

pair!(borrow_conditional_refill,
    "fn f(k: bool) { mut a = box(1u8); mut b = box(2u8); r = if k { &mut a } else { &mut b };
        old = *r; *r := box(9u8); print(old); print(a); print(b) }
     fn main() { f(false) }" => "2\n1\n9\n",
    "fn f(k: bool) { mut a = box(1u8); mut b = box(2u8); r = if k { &mut a } else { &mut b };
        old = *r; a := old }" => Ownership, "is not put back");

pair!(borrow_linear_refill_at_join,
    tx!("fn f(r: &mut Tx) { *r := *r }
         fn main() { mut t = Tx { id: 3 }; f(&mut t); Tx { id } = t; print(id) }") => "3\n",
    tx!("fn f(r: &mut Tx, k: bool) { if k { old = *r; Tx { id } = old }; *r := Tx { id: 2 } }")
        => Ownership, "overwrite");

pair!(borrow_partial_refill,
    "struct P { a: Box<u8>, b: u8 }
     fn f(r: &mut P) { old = r.a; print(r.b); r.a := old }
     fn main() { mut p = P { a: box(3u8), b: 4 }; f(&mut p); print(p.a) }" => "4\n3\n",
    "struct P { a: Box<u8>, b: u8 }
     fn f(r: &mut P) { old = r.a; print(r); r.a := old }" => Ownership, "is not put back");

pair!(borrow_loop_exit,
    "fn main() { mut x = 1u8; mut r: &u8; loop { r := &x; break }; print(*r); x := 2 }" => "1\n",
    "fn main() { mut x = 1u8; mut r: &u8; loop { r := &x; break }; x := 2; print(*r) }" => Ownership, "borrowed");

pair!(borrow_stored_result,
    "fn main() { x = 2u8; mut t = (1u8,&x); t.1 := &t.0; print(*(t.1)) }" => "1\n",
    "pub fn first(t: &(u8,&u8)) -> &u8 { &t.0 }
     fn main() { x = 2u8; mut t = (1u8,&x); t.1 := first(&t); print(*(t.1)) }" => Ownership, "borrowed");

pair!(borrow_late_formation,
    include_str!("borrow/two-phase-ok.mt") => "C { n: 2 }\n",
    include_str!("borrow/late-view-receiver-bad.mt") => Ownership, "cannot read `c.n`");

pair!(array_store,
    include_str!("array/store-ok.mt") => "[0, 5, 0, 0]\n",
    include_str!("array/store-bad.mt") => Type(NotMutable), "not declared `mut`");

pair!(array_last_use,
    include_str!("array/last-use-ok.mt") => "1\n",
    include_str!("array/last-use-bad.mt") => Ownership, "cannot write `a[1]`");

pair!(array_nic,
    include_str!("array/nic-ok.mt") => "9\n",
    include_str!("array/nic-bad.mt") => Ownership, "borrowed");

pair!(array_move,
    include_str!("array/move-ok.mt") => "2\n",
    include_str!("array/move-bad.mt") => Ownership, "indexed");

pair!(array_repeat,
    include_str!("array/repeat-ok.mt") => "2\n[1, 2]\n",
    include_str!("array/repeat-bad.mt") => Type(Mismatch), "incompatible");

pair!(array_view,
    "fn pick(r: &mut [u8; 2], i: u32) -> &mut u8 { &mut r[i] }
     fn main() { mut a = [2u8, 4]; r = &mut a; (*r)[0] := 6; p = pick(r, 1); *p := 7; print(a) }" => "[6, 7]\n",
    "fn bad(a: [(&u8,); 2]) {}" => Type(InvalidView), "view");

pair!(array_repeat_once,
    "fn next(p: &mut u8) -> u8 { *p := *p + 1; *p }
     fn main() { mut n = 0u8; print([next(&mut n); 3]); print([next(&mut n); 0]); print(n) }" => "[1, 1, 1]\n[]\n2\n",
    "fn bad(a: [u8; 1]) -> [u8; 2] { a }" => Type(Mismatch), "incompatible");

pair!(array_linear,
    tx!("fn pack(t: Tx) -> [Tx; 1] { [t] }
         fn pass(a: [Tx; 1]) -> [Tx; 1] { print(len(a)); a }
         fn main() { print(1u8) }") => "1\n",
    tx!("fn bad(a: [Tx; 1]) { print(len(a)) }") => Ownership, "linear");

pair!(array_nested,
    "fn main() { mut a = [[1u8, 2]; 2]; b = a; mut i = 1usize; r = &mut a[i][0];
         i := 0; *r := 5; print(a); print(b); print(len(&a[i])) }" => "[[1, 2], [5, 2]]\n[[1, 2], [1, 2]]\n2\n",
    "fn bad(x: &u8) { a = [(x,)] }" => Type(InvalidView), "view");

pair!(array_index_type,
    "fn f(a: [u8; 2]) -> u32 { i = 1; print(a[i]); i }
     fn main() { print(f([3, 7])) }" => "7\n1\n",
    "fn bad(a: [u8; 2]) { print(a[true]) }" => Type(Mismatch), "incompatible");

const TX: &str = "linear struct Tx { id: u32 }
fn begin(id: u32) -> Tx { Tx { id: id } }
fn rollback(t: Tx) {
    Tx { id } = t
    print(id)
}
";

pair!(if_let_scope,
    "enum Opt { Some(u8), Empty }
     fn main() { if let Some(x) = Some(7) { print(x) } }" => "7\n",
    "enum Opt { Some(u8), Empty }
     fn main() { if let Some(x) = Empty {} else { print(x) } }" => DiagnosticKind::Type(infer::ErrorKind::UnboundVariable), "x");

pair!(if_let_linear_discard,
    &format!("{TX}fn main() {{
        p = (begin(2), false)
        if let (t, true) = p {{ rollback(t) }} else {{ (t, _) = p; rollback(t) }}
    }}") => "2\n",
    &format!("{TX}fn main() {{ if let (t, true) = (begin(2), false) {{ rollback(t) }} }}") => Ownership, "linear value is dropped");

pair!(while_let_restore,
    "enum Opt { Some(Box<u8>), Empty }
     fn main() { mut p = Some(box(3)); while let Some(b) = p { print(unbox(b)); p := Empty } }" => "3\n",
    "enum Opt { Some(Box<u8>), Empty }
     fn main() { mut p = Some(box(3)); while let Some(b) = p { print(unbox(b)) } }" => Ownership, "moved");

pair!(place_match_discard,
    &format!("{TX}fn show(r: &mut (Tx, bool)) {{
        match *r {{ (_, flag) -> print(flag) }}
    }}
    fn main() {{
        mut p = (begin(1), true)
        show(&mut p)
        (t, b) = p
        rollback(t)
    }}") => "true\n1\n",
    &format!("{TX}fn replace(r: &mut (Tx, bool)) {{
        match *r {{ (_, flag) -> print(flag) }}
        *r := (begin(2), false)
    }}
    fn main() {{
        mut p = (begin(1), true)
        replace(&mut p)
        (t, b) = p
        rollback(t)
    }}") => DiagnosticKind::Ownership, "overwrite a linear value");

pair!(array_destructure,
    &format!("{TX}fn main() {{
        [x, y] = [begin(1), begin(2)]
        rollback(y)
        rollback(x)
    }}") => "2\n1\n",
    &format!("{TX}fn main() {{
        [x, _] = [begin(1), begin(2)]
        rollback(x)
    }}") => DiagnosticKind::Ownership, "linear value is dropped");

pair!(consuming_loop_order,
    &format!("{TX}fn main() {{
        for t in [begin(1), begin(2), begin(3)] {{
            rollback(t)
        }}
    }}") => "1\n2\n3\n",
    &format!("{TX}fn main() {{
        for t in [begin(1), begin(2)] {{
            rollback(t)
            break
        }}
    }}") => DiagnosticKind::Ownership, "leaving the loop");

pair!(copy_loop_evaluates_once,
    "fn main() {
        mut a = [1u8, 2]
        for x in a {
            a := [9u8, 9]
            print(x)
        }
        print(a)
    }" => "1\n2\n[9, 9]\n",
    "fn main() {
        a = [box(1u8), box(2u8)]
        for b in a {
            print(unbox(b))
        }
        print(a)
    }" => DiagnosticKind::Ownership, "use of moved value `a`");

pair!(exclusive_loop,
    "fn main() {
        mut a = [1u8, 2]
        for x in &mut a {
            *x := *x + 10
        }
        print(a)
    }" => "[11, 12]\n",
    "fn main() {
        mut a = [1u8, 2]
        for x in &mut a {
            *x := a[1]
        }
    }" => DiagnosticKind::Ownership, "borrowed");

pair!(range_loop,
    "fn main() {
        a = [5u8, 6, 7]
        for i in 0..len(a) {
            print(a[i])
        }
        for i in 2..2 {
            print(i)
        }
    }" => "5\n6\n7\n",
    "fn main() {
        for i in 0..true {
            print(i)
        }
    }" => DiagnosticKind::Type(infer::ErrorKind::Mismatch), "");

pair!(guard_binding_call,
    include_str!("guard/binding-read-ok.mt") => "1\n",
    include_str!("guard/binding-call-bad.mt") => Ownership, "cannot move or modify the match subject in a guard");

pair!(print_activates_exclusive_arguments,
    "fn main() { mut x = 1u8; s = &x; print(&x); print(*s); print(&mut x) }" => "1\n1\n1\n",
    "fn main() { mut x = 1u8; s = &x; print(&mut x); print(*s) }" => Ownership, "while it is borrowed");

pair!(print_in_guard,
    "fn main() { mut n = 1u8; match n { _ if { print(&n); false } -> (), _ -> () } }" => "1\n",
    "fn main() { mut n = 1u8; match n { _ if { print(&mut n); false } -> (), _ -> () } }" => Ownership, "cannot move or modify the match subject in a guard");

#[test]
fn moving_a_linear_field_through_a_field_view() {
    let direct = include_str!("borrow/linear-field-view-bad.mt");
    for src in [
        direct.to_owned(),
        direct.replace("&mut o.b", "&mut (&mut o).b"),
        "linear struct Outer { b: Box<u8> }
         fn replace(p: &mut Outer) { r = &mut p.b; old = *r; *r := box(2u8) }"
            .into(),
    ] {
        let d = &check(&src).unwrap_err()[0];
        assert_eq!(d.kind, Ownership);
        assert!(
            d.message.contains("it points into linear value"),
            "{}",
            d.message
        );
    }
}

pair!(shared_use_before_exclusive_use,
    "fn read(r: &u8) { print(*r) }
     fn inc(r: &mut u8) { *r := *r + 1 }
     fn main() { mut n = 1u8; f = r -> { read(r); inc(r) }; f(&mut n);
         g = r -> { read(r); read(r) }; g(&n); g(&mut n) }" => "1\n2\n2\n2\n2\n",
    "fn read(r: &u8) { print(*r) }
     fn inc(r: &mut u8) { *r := *r + 1 }
     fn main() { n = 1u8; f = r -> { read(r); inc(r) }; f(&n) }" => Type(Mismatch), "incompatible");

pair!(copy_value_receiver_inferred_from_method_argument,
    "copy enum Opt<a> { None, Some(a) }
     impl Opt<a> { fn unwrap_or(self, other: a) -> a { match self { None -> other, Some(v) -> v } } }
     fn main() { x = None; print((&x).unwrap_or(7u8)) }" => "7\n",
    "copy enum Opt<a> { None, Some(a) }
     impl Opt<a> { fn unwrap_or(self, other: a) -> a { match self { None -> other, Some(v) -> v } } }
     fn main() { x = None; print((&x).unwrap_or(box(7u8))) }" => Type(Mismatch), "incompatible");

pair!(copy_value_receiver_with_integer_meta,
    "copy struct Wrap<a> { n: a }
     impl Wrap<a> { fn get(self) -> a { self.n } }
     fn main() { w = Wrap { n: 1 }; xs = [2u8]; print(xs[(&w).get() - 1]) }" => "2\n",
    "copy struct Wrap<a> { n: a }
     impl Wrap<a> { fn get(self) -> a { self.n } }
     fn main() { w = Wrap { n: box(1u8) }; print((&w).get()) }" => Type(Mismatch), "incompatible");

#[test]
fn exclusive_field_reborrow_in_guard() {
    let src = include_str!("guard/binding-call-bad.mt").replace("bump(r);", "s = &mut *r;");
    let d = &check(&src).unwrap_err()[0];
    assert_eq!(d.kind, Ownership);
    assert_eq!(
        d.message,
        "cannot move or modify the match subject in a guard"
    );
}

pair!(linear_view_returned_by_call,
    "linear struct Outer { n: u8 }
     fn whole(o: &mut Outer) -> &mut Outer { o }
     fn main() { mut o = Outer { n: 1 }; r = whole(&mut o); old = *r; *r := Outer { n: 2 };
         print(*(&o.n)); s = &mut o.n; print(*s); Outer { n } = old; Outer { n } = o }" => "2\n2\n",
    "linear struct Outer { b: Box<u8> }
     fn field(o: &mut Outer) -> &mut Box<u8> { &mut o.b }
     fn replace(p: &mut Outer) { r = field(p); old = *r; *r := box(2u8) }" => Ownership, "it points into linear value");

pair!(ret_title,
    include_str!("ret/title-call-ok.mt") => "3\n",
    include_str!("ret/title-call-bad.mt") => Ownership, "borrowed");

pair!(ret_title_mut,
    include_str!("ret/mut-title-ok.mt") => "7\n8\n",
    include_str!("ret/mut-title-bad.mt") => Ownership, "borrowed");

pair!(ret_tuple,
    include_str!("ret/tuple-ok.mt") => "5\n6\n",
    include_str!("ret/tuple-bad.mt") => Ownership, "borrowed");

pair!(ret_mutual_recursion,
    "struct D { a: u8, b: u8, c: u8 }
     fn f(d: &D, k: u8) -> &u8 { if k == 0 { &d.a } else { g(d, k - 1) } }
     fn g(d: &D, k: u8) -> &u8 { if k == 0 { &d.b } else { f(d, k - 1) } }
     fn main() { mut d = D { a: 1, b: 2, c: 3 }; r = f(&d, 1); d.c := 4; print(*r) }" => "2\n",
    "struct D { a: u8, b: u8, c: u8 }
     fn f(d: &D, k: u8) -> &u8 { if k == 0 { &d.a } else { g(d, k - 1) } }
     fn g(d: &D, k: u8) -> &u8 { if k == 0 { &d.b } else { f(d, k - 1) } }
     fn main() { mut d = D { a: 1, b: 2, c: 3 }; r = f(&d, 1); d.b := 4; print(*r) }" => Ownership, "borrowed");

pair!(ret_public_signature,
    include_str!("ret/wrap-pub-ok.mt") => "3\n",
    include_str!("ret/title-pub-bad.mt") => Ownership, "cannot write `d.body.n`");

pair!(ret_public_cycle,
    include_str!("ret/chain-ok.mt") => "3\n3\n",
    include_str!("ret/pub-cycle-bad.mt") => Ownership, "cannot write `d.body.n`");

pair!(footprint_view_holes,
    "struct P { a: Box<u8>, b: u32 }
     fn reset_b(p: &mut P) { p.b := 7 }
     fn get_b(p: &P) -> &u32 { &p.b }
     fn run(r: &mut P) {
         t = r.a
         reset_b(r)
         v = get_b(r)
         print(*v)
         r.a := t
     }
     fn main() { mut p = P { a: box(1u8), b: 2 }; run(&mut p); print(unbox(p.a)) }" => "7\n1\n",
    "struct P { a: Box<u8>, b: u32 }
     fn get_a(p: &P) -> &Box<u8> { &p.a }
     fn run(r: &mut P) { t = r.a; v = get_a(r); print(*v); r.a := t }
     fn main() { mut p = P { a: box(1u8), b: 2 }; run(&mut p) }" => Ownership, "is not put back");

pair!(footprint_move_in_later_arg_of_ret_origin,
    "struct P { a: Box<u8>, b: Box<u8> }
     fn second(p: &P, n: u8) -> &Box<u8> { &p.b }
     fn main() {
         mut p = P { a: box(1u8), b: box(2u8) }
         r = second(&p, { t = p.a; unbox(t) })
         print(*r)
     }" => "2\n",
    "struct P { a: Box<u8>, b: Box<u8> }
     fn second(p: &P, n: u8) -> &Box<u8> { &p.b }
     fn main() {
         mut p = P { a: box(1u8), b: box(2u8) }
         r = second(&p, { t = p.b; unbox(t) })
         print(*r)
     }" => Ownership, "moved");

pair!(footprint_recursive_compaction_and_tuple_formation,
    "struct Sub { a: u8, b: u8 }
     struct D { sub: Sub, keep: u8 }
     fn f(d: &mut D, k: u8) {
         if k == 0 {
             print(d.sub.a)
             print(d.sub.b)
         } else {
             g(d, k - 1)
         }
     }
     fn g(d: &mut D, k: u8) {
         d.sub := Sub { a: 9, b: 8 }
         f(d, k)
     }
     fn main() {
         mut d = D { sub: Sub { a: 1, b: 2 }, keep: 5 }
         w = &d.keep
         f(&mut d, 1)
         print(*w)
     }" => "9\n8\n5\n",
    "struct D { title: u32, n: u32 }
     fn both(x: &mut D, y: &mut D) -> (&mut u32, &mut u32) { (&mut x.title, &mut y.title) }
     fn main() {
         mut d = D { title: 1, n: 2 }
         t = both(&mut d, &mut d)
         *(t.0) := 10
         print(d.title)
     }" => Ownership, "borrowed");

#[test]
fn repl_preserves_views_outside_callee_footprint() {
    let mut session = mutual::ReplSession::default();
    let mut submit = |src: &str| {
        let mut out = Vec::new();
        let tree = syntax::parse_submission(src).into_result().unwrap();
        session.submit(tree, &mut out).map(|_| out)
    };
    submit(
        "struct L { a: u8, b: u8 }
         fn set_a(l: &mut L) { l.a := 9 }
         fn set_b(l: &mut L) { l.b := 7 }",
    )
    .unwrap();
    submit("mut lx = L { a: 1, b: 2 }; wb = &lx.b").unwrap();
    assert_eq!(submit("set_a(&mut lx); print(*wb)").unwrap(), b"2\n");
    submit("set_b(&mut lx)").unwrap();
    let rejected = submit("print(*wb)").unwrap_err();
    assert_eq!(rejected.diagnostics[0].kind, Ownership);
    assert!(rejected.diagnostics[0].message.contains("invalidated"));
}
