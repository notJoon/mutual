//! Step 5b-1: a call to a private function borrows only its `use` footprint and forms the views
//! its `ret` may return. Each accept program fails on main before 5b-1 (the call borrows whole
//! arguments); each reject program must stay rejected.
use mutual::{check, eval, DiagnosticKind::Ownership};

macro_rules! pair {
    ($case:ident, $name:literal => $output:literal, $message:literal) => {
        pair!($case, include_str!(concat!("footprint/", $name, "-ok.mt")) => $output,
            include_str!(concat!("footprint/", $name, "-bad.mt")) => $message);
    };
    ($case:ident, $accept:expr => $output:literal, $reject:expr => $message:literal) => {
        #[test]
        fn $case() {
            let checked = check($accept).unwrap_or_else(|e| panic!("{e:?}"));
            let mut out = Vec::new();
            eval(&checked, &mut out).unwrap();
            assert_eq!(String::from_utf8(out).unwrap(), $output);
            let errors = check($reject).unwrap_err();
            assert!(
                errors
                    .iter()
                    .any(|d| d.kind == Ownership && d.message.contains($message)),
                "{errors:?}"
            );
        }
    };
}

pair!(lexer, "lexer" => "7\n2\n", "borrowed");
pair!(demote, "demote" => "7\n7\n", "borrowed");
pair!(title_body, "title-body" => "3\n1\n", "borrowed");
pair!(driver, "driver" => "Stats { bytes: 12, pkts: 2 }\n", "borrowed");
pair!(view_receiver, "view-receiver" => "4\n1\n", "borrowed");
pair!(partial_move, "partial" => "2\n1\n", "moved");
pair!(store_moved, "store-moved" => "P { a: 1, b: 0 }\n", "moved");
pair!(argument_move, "arg-move" => "2\nS { n: 3, b: 4 }\n", "moved");
pair!(sibling_slots, "sibling" => "S { a: 1, b: 3 }\n", "borrowed");
pair!(double_mut, "double-mut" => "S { a: 5, b: 6 }\n", "borrowed");
pair!(shared_argument, "shared-arg" => "5\n", "borrowed");
pair!(demote_chain, "demote-chain" => "1\n9\n", "borrowed");
pair!(panic_path, "panic-path" => "4\n", "borrowed");
pair!(ret_moved, "ret-moved" => "2\n1\n", "moved");
pair!(formation, "formation" => "2\nD { title: 3, n: 2 }\n", "borrowed");
pair!(reborrow_body, "reborrow-body" => "4\n", "borrowed");
pair!(compose, "compose" => "4\n", "borrowed");
pair!(recursive, "recursive" => "3\n", "borrowed");
pair!(empty_footprint, "empty" => "7\n", "moved");
pair!(public_signature, "public" => "4\n", "borrowed");
pair!(move_path, "move-path" => "2\n", "borrowed");

// Found by the blind 5b-1 implementations and probes: each reject program passed the check in at
// least one implementation and then failed at run time.
pair!(view_slot, "view-slot" => "2\n", "moved value `t`");
pair!(late_argument, "late-argument" => "1\n9\n", "`p.a`");
pair!(late_alias, "late-alias" => "1\n", "`p.a`");

// Decisions after the blind implementations (meeting note §7). Condition 4 holds in both accept
// programs because only one slot touches the place inside the callee, so the call matches inline.
pair!(slot_result, "slot-result" => "1\n", "borrowed");
pair!(slot_result_mut, "slot-result-mut" => "1\nD { a: 5, b: 2, c: 3 }\n", "borrowed");
// A view bound in a body must be used.
pair!(unused_view, "unused-view" => "P { a: 3, b: 2 }\n", "never used");

// PR #5 review: one call is one transition at the call site. The argument loans cover the storage
// the footprint resolves to, entry initialization is checked once at the call, result components
// are formed in order, and a bound view slot must be live right after its definition.
pair!(opaque_origin, "opaque-origin" => "10\nD { header: H { pad: 9, title: 1 }, other: 2 }\n", "borrowed");
pair!(public_tuple, "public-tuple" => "D { title: 3, n: 2 }\n", "borrowed");
pair!(wrap_tuple, "wrap-tuple" => "D { title: 3, n: 2 }\n", "borrowed");
pair!(closure_tuple, "closure-tuple" => "3\n2\n", "borrowed");
pair!(discard_result, "discard-result" => "D { title: 1, n: 2 }\nD { title: 3, n: 4 }\n", "borrowed");
pair!(hole_alias, "hole-alias" => "1\n9\n", "moved");
pair!(tuple_view, "tuple-view" => "2\n", "`t.0` holds a view that is never used");
pair!(overwrite_view, "overwrite-view" => "1\n2\n", "never used");

// Inline programs. The hole a view leaves is tracked per view rather than per owner, an exclusive
// argument written after a shared one conflicts only where the footprints overlap, a recursive
// footprint compacts a child read under a parent write, and `_` and loop bindings are exempt from
// the must-use rule.
pair!(view_holes,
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
     fn main() { mut p = P { a: box(1u8), b: 2 }; run(&mut p) }" => "is not put back");

// The exclusive argument forms after the shared one and conflicts only where the footprints overlap.
pair!(late_exclusive_argument,
    "struct L { buf: [u8; 2], pos: u8 }
     fn f(l: &mut L, p: &u8) { l.buf[0] := *p }
     fn main() { mut lx = L { buf: [4, 5], pos: 1 }; f(&mut lx, &lx.pos); print(lx.buf[0]) }" => "1\n",
    "struct L { buf: [u8; 2], pos: u8 }
     fn f(l: &mut L, p: &u8) { l.pos := *p }
     fn main() { mut lx = L { buf: [4, 5], pos: 1 }; f(&mut lx, &lx.pos); print(lx.buf[0]) }" => "borrowed");

pair!(recursive_compaction_and_tuple_formation,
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
     }" => "borrowed");

pair!(unused_view_discard,
    "fn main() { a = [1u8, 2]; mut n = 0u8; for _ in &a { n := n + 1 }; _ = &a; print(n) }" => "2\n",
    "fn main() { a = [1u8, 2]; mut n = 0u8; for x in &a { n := n + 1 }; print(n) }" => "never used");
