use mutual::{check, DiagnosticKind::*};

macro_rules! accepts {
    ($($case:ident: $src:literal => [$($name:literal: $ty:literal),+]),* $(,)?) => {$(
        #[test]
        fn $case() {
            let checked = check($src).unwrap();
            $(assert_eq!(checked.signature($name), Some($ty));)+
        }
    )*};
}

accepts! {
    add: "fn add(x, y: i32) -> i32 { x + y }" => ["add": "(i32, i32) -> i32"],
    fact: "fn fact(n: u64) -> u64 { if n == 0 { 1 } else { n * fact(n - 1) } }" => ["fact": "u64 -> u64"],
    parity: "fn even(n: u8) -> bool { if n == 0 { true } else { odd(n - 1) } }
             fn odd(n: u8) -> bool { if n == 0 { false } else { even(n - 1) } }" => ["even": "u8 -> bool", "odd": "u8 -> bool"],
    generic: "fn id<a>(x: a) -> a { x }
              fn main() { print(id(1u8)); print(id(true)) }" => ["id": "forall a. a -> a", "main": "() -> ()"],
    higher_rank: "fn both(f: forall a. a -> a) -> bool { x = f(1i32); f(true) }" => ["both": "(forall a. a -> a) -> bool"],
    lambda: "fn twice(f: i32 -> i32, x: i32) -> i32 { f(f(x)) }
             fn main() -> i32 { twice(y -> y + 1, 3) }" => ["twice": "(i32 -> i32, i32) -> i32", "main": "() -> i32"],
    sum: "fn sum(n: u32) -> u32 { mut s = 0; mut i = 0; while i < n { i := i + 1; s := s + i }; s }" => ["sum": "u32 -> u32"],
    early_return: "fn f(b: bool) -> u16 { if b { return 1 }; return 2 }" => ["f": "bool -> u16"],
    local_annotation: "fn main() { id = (x -> x : forall a. a -> a); print(id(true)); print(id(1u8)) }" => ["main": "() -> ()"],
    shadow: "fn f() -> bool { mut x: u8; x := 2; x = true; x }" => ["f": "() -> bool"],
}

macro_rules! rejects {
    ($($case:ident: $src:literal => $kind:ident, $mark:literal),* $(,)?) => {$(
        #[test]
        fn $case() {
            let src = $src;
            let errors = check(src).unwrap_err();
            let start = src.rfind($mark).unwrap();
            assert!(errors.iter().any(|e| e.kind == $kind && e.span.start == start
                && e.span.end == start + $mark.len() && !e.message.is_empty()), "{errors:?}");
        }
    )*};
}

rejects! {
    ambiguous: "// 한글\nfn f() { x = 1 }" => AmbiguousInteger, "1",
    integer_bool: "fn f() -> bool { 1 }" => Mismatch, "1",
    widening: "fn f(x: i32) -> i64 { x }" => Mismatch, "x",
    immutable: "fn f() { x = 1i32; x := 2i32 }" => NotMutable, "x",
    outside: "fn f() { break }" => BreakOutsideLoop, "break",
    condition: "fn f(x: i32) -> i32 { if x { 1 } else { 2 } }" => Mismatch, "x",
    unbound: "fn f() -> i32 { g() }" => UnboundVariable, "g",
    structure: "struct S { }" => Unsupported, "struct S { }",
    reference: "fn f(x: &i32) { }" => Unsupported, "&i32",
    escape: "fn f() { g = x -> (y -> x : forall a. a -> a) }" => SkolemEscape, "y -> x",
    syntax_error: "fn f() { @ }" => Parse, "@",
    mono_local: "fn f() { id = x -> x; print(id(true)); print(id(1u8)) }" => Mismatch, "1u8",
    bound: "fn f<a: Ord>() {}" => Unsupported, "a: Ord",
}

accepts! {
    nary: "fn apply(f: (i32, i32) -> i32) -> i32 { (f : (i32, i32) -> i32)(1, 2) }
           fn main() -> i32 { apply((x, y) -> x + y) }" => ["main": "() -> i32"],
    max: "fn f() -> u8 { 255u8 }" => ["f": "() -> u8"],
    min: "fn f() -> i8 { -128i8 }" => ["f": "() -> i8"],
    tuple_arg: "fn f(g: ((i32, i32)) -> bool, p: (i32, i32)) -> bool { g(p) }" => ["f": "(((i32, i32)) -> bool, (i32, i32)) -> bool"],
}

rejects! {
    arity: "fn add(x, y: i32) -> i32 { x + y }\nfn f() -> i32 { add(1) }" => ArityMismatch, "add(1)",
    too_big: "fn f() -> u8 { 300 }" => IntegerOutOfRange, "300",
    suffix_range: "fn f() { print(256u8) }" => IntegerOutOfRange, "256u8",
    too_small: "fn f() -> i8 { -129i8 }" => IntegerOutOfRange, "-129i8",
}

rejects! {
    unknown_suffix: "fn f() { print(1foo) }" => Parse, "1foo",
}

#[test]
fn duplicate_function_points_to_second_name() {
    let src = "fn main() -> u8 { 1 }\nfn main() -> u8 { 2 }";
    let errors = check(src).unwrap_err();
    assert_eq!(errors.len(), 1);
    assert_eq!(errors[0].span.start, src.rfind("main").unwrap());
    assert_eq!(&src[errors[0].span.start..errors[0].span.end], "main");
    assert_eq!(errors[0].message, "duplicate function definition");
}

#[test]
fn type_at_records_checked_expressions_and_quantified_lambda() {
    use infer::InferredType::{All, Bool};
    let src =
        "fn main() -> bool { id = (x -> x : forall a. a -> a); if true { false } else { true } }";
    let checked = check(src).unwrap();
    let ty = |expr: &str| {
        let start = src.find(expr).unwrap();
        checked.type_at(mutual::Span {
            start,
            end: start + expr.len(),
        })
    };
    assert_eq!(ty("if true { false } else { true }"), Some(&Bool));
    assert_eq!(ty("{ false }"), Some(&Bool));
    assert!(matches!(ty("x -> x"), Some(All(..))));
    assert!(matches!(ty("(x -> x : forall a. a -> a)"), Some(All(..))));
}

#[test]
fn parse_diagnostic_preserves_previous_operator() {
    let src = "fn f() { a < b < c }";
    let errors = check(src).unwrap_err();
    let (span, label) = errors[0].related.unwrap();
    assert_eq!(span, mutual::Span { start: 11, end: 12 });
    assert_eq!(label, "previous operator here");
    assert_eq!(errors[0].span.start, 15);
}
