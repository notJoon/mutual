use infer::ErrorKind::{Mismatch, OccursCheck, SkolemEscape};
use mutual::{check, DiagnosticKind};

macro_rules! accepts {
    ($($name:ident: $src:literal),* $(,)?) => {$(
        #[test]
        fn $name() { check($src).unwrap(); }
    )*};
}

macro_rules! rejects {
    ($($name:ident: $src:literal => $kind:expr),* $(,)?) => {$(
        #[test]
        fn $name() {
            let errors = check($src).unwrap_err();
            assert_eq!(errors.len(), 1, "{errors:?}");
            assert_eq!(errors[0].kind, DiagnosticKind::Type($kind));
        }
    )*};
}

accepts! {
    constant: "fn constant<a,b>(x: a) -> b -> a { y -> x }",
    int_id: "fn f() -> i32 { (x -> x : i32 -> i32)(1) }",
    pass_id: "fn g(f: forall a. a -> a) -> i32 { f(1) }
              fn test() -> i32 { g(x -> x) }",
    specialize: "fn id<a>(x: a) -> a { x }
                 fn g(f: i32 -> i32) -> i32 { f(1) }
                 fn test() -> i32 { g(id) }",
    deep: "fn test(f: forall a. i32 -> a -> a) -> bool {
        g = (f : i32 -> forall b. b -> b); g(0)(false)
    }",
    deep_reverse: "fn test(f: i32 -> forall a. a -> a) -> bool {
        g = (f : forall b. i32 -> b -> b); g(0)(false)
    }",
    meta_split: "fn f() { split = x -> (x : (forall a. a -> a) -> i32);
                          use_it = (split : ((bool -> bool) -> i32) -> (forall b. b -> b) -> i32) }",
    forall_association: "fn f() { g = (x -> y -> y : forall a b. a -> b -> b); print(g(1u8)(true)) }",
    parentheses: "fn f() { g = (x -> x(1) : (i32 -> bool) -> bool) }",
    annotated_argument_contravariance: "fn f() { g = ((x: i32 -> i32) -> x(1) : (forall a. a -> a) -> i32) }",
    restore_shadowed_binding: "fn f() -> bool { x = true; y = (x -> x)(1i32); x }",
    rank_three: "fn f(h: ((forall a. a -> a) -> i32) -> bool) -> bool {
        h(g -> { t = g(true); g(1i32) })
    }",
    instantiate_between_arguments: "fn f(g: i32 -> forall a. a -> a) -> bool { g(0)(true) }",
}

rejects! {
    mono: "fn f() { h = g -> { x = g(1i32); g(true) } }" => Mismatch,
    bad_annotation: "fn f() { id = (x -> 1i32 : forall a. a -> a) }" => Mismatch,
    pass_constant: "fn g(f: forall a. a -> a) -> i32 { f(1) }
                    fn test() -> i32 { g(x -> 1i32) }" => Mismatch,
    overgeneralize: "fn g(f: forall a. a -> a) -> i32 { f(1) }
                     fn test() -> i32 { id = (x -> x : i32 -> i32); g(id) }" => Mismatch,
    occurs: "fn f() { g = x -> x(x) }" => OccursCheck,
    polymorphic_meta_rejected: "fn test(f: (((forall a. a -> a) -> i32) -> i32) -> i32) -> i32 {
        f((x -> x : forall b. b -> b))
    }" => SkolemEscape,
    let_keeps_outer_meta_monomorphic: "fn test() { h = f -> { g = f; x = g(1i32); g(true) } }" => Mismatch,
    rank_three_wrong_result: "fn f(h: ((forall a. a -> a) -> i32) -> bool) -> bool {
        h(g -> { t = g(1i32); g(true) })
    }" => Mismatch,
}
