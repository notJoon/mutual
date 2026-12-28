use infer::{infer_str, Error::*};

macro_rules! cases {
    ($($name:ident: $src:literal => $expected:expr),* $(,)?) => {$(
        #[test]
        fn $name() { assert_eq!(infer_str($src).as_deref(), $expected); }
    )*};
}
cases! {
    identity: r"\x. x" => Ok("forall a. a -> a"),
    constant: r"\x. \y. x" => Ok("forall a b. a -> b -> a"),
    let_id: r"let id = \x. x in id 1" => Ok("Int"),
    let_poly: r"let id = \x. x in let a = id 1 in id true" => Ok("Bool"),
    rank_two: r"\(f : forall a. a -> a). let x = f 1 in f true" => Ok("(forall a. a -> a) -> Bool"),
    mono: r"\f. let x = f 1 in f true" => Err(&Mismatch),
    annotation: r"(\x. x : forall a. a -> a)" => Ok("forall a. a -> a"),
    int_id: r"(\x. x : Int -> Int)" => Ok("Int -> Int"),
    bad_annotation: r"(\x. 1 : forall a. a -> a)" => Err(&Mismatch),
    pass_id: r"let g = (\f. f 1 : (forall a. a -> a) -> Int) in g (\x. x)" => Ok("Int"),
    pass_constant: r"let g = (\f. f 1 : (forall a. a -> a) -> Int) in g (\x. 1)" => Err(&Mismatch),
    specialize: r"let id = \x. x in (\(f : Int -> Int). f 1) id" => Ok("Int"),
    overgeneralize: r"let id = (\x. x : Int -> Int) in (\(f : forall a. a -> a). f 1) id" => Err(&Mismatch),
    deep: r"\(f : forall a. Int -> a -> a). let g = (f : Int -> forall b. b -> b) in g 0 false" => Ok("(forall a. Int -> a -> a) -> Bool"),
    deep_reverse: r"\(f : Int -> forall a. a -> a). let g = (f : forall b. Int -> b -> b) in g 0 false" => Ok("(Int -> (forall a. a -> a)) -> Bool"),
    escape: r"\x. (\y. x : forall a. a -> a)" => Err(&SkolemEscape),
    occurs: r"\x. x x" => Err(&OccursCheck),
    meta_split: r"\x. (x : (forall a. a -> a) -> Int)" => Ok("forall a. ((a -> a) -> Int) -> (forall b. b -> b) -> Int"),
    polymorphic_meta_rejected: r"\(f : (((forall a. a -> a) -> Int) -> Int) -> Int). f (\x. x : forall b. b -> b)" => Err(&SkolemEscape),
    unbound: "y" => Err(&UnboundVariable),
    forall_association: r"(\x. \y. y : forall a b. a -> b -> b)" => Ok("forall a b. a -> b -> b"),
    parentheses: r"(\f. f 1 : (Int -> Bool) -> Bool)" => Ok("(Int -> Bool) -> Bool"),
    annotation_precedence: r"(\x. x 1 : (Int -> Bool) -> Bool)" => Ok("(Int -> Bool) -> Bool"),
    malformed: r"(\x. x : Int ->)" => Err(&Parse),
    annotated_argument_contravariance: r"(\(f : Int -> Int). f 1 : (forall a. a -> a) -> Int)" => Ok("(forall a. a -> a) -> Int"),
}

cases! {
    restore_shadowed_binding: r"let x = true in let y = (\x. x) 1 in x" => Ok("Bool"),
    let_keeps_outer_meta_monomorphic: r"\f. let g = f in let x = g 1 in g true" => Err(&Mismatch),
    rank_three: r"\(f : ((forall a. a -> a) -> Int) -> Bool). f (\g. let t = g true in g 1)" => Ok("(((forall a. a -> a) -> Int) -> Bool) -> Bool"),
    rank_three_wrong_result: r"\(f : ((forall a. a -> a) -> Int) -> Bool). f (\g. let t = g 1 in g true)" => Err(&Mismatch),
    instantiate_between_arguments: r"\(f : Int -> forall a. a -> a). f 0 true" => Ok("(Int -> (forall a. a -> a)) -> Bool"),
}

#[test]
fn deeply_nested_syntax_returns_an_error() {
    let n = 8192;
    for src in [
        format!("{}0{}", "(".repeat(n), ")".repeat(n)),
        format!("{}0", r"\x. ".repeat(n)),
        format!("(0 : {}Int)", "Int -> ".repeat(n)),
        format!("(0 : {}Int)", "forall a. ".repeat(n)),
    ] {
        assert_eq!(infer_str(&src), Err(NestingLimit));
    }
}

#[test]
fn nesting_limit_is_shared_with_annotations() {
    let wrapped = |n: usize, body: &str| format!("{}{body}{}", "(".repeat(n), ")".repeat(n));
    assert_eq!(infer_str(&wrapped(63, "0")).as_deref(), Ok("Int"));
    assert_eq!(infer_str(&wrapped(64, "0")), Err(NestingLimit));
    assert_eq!(infer_str(&wrapped(61, "(0 : (Int))")).as_deref(), Ok("Int"));
    assert_eq!(infer_str(&wrapped(62, "(0 : (Int))")), Err(NestingLimit));
}

#[test]
fn application_depth_includes_its_left_operand() {
    let src = |args: usize| format!(r"let id = \x. x in {}true", "id ".repeat(args));
    assert_eq!(infer_str(&src(62)).as_deref(), Ok("Bool"));
    assert_eq!(infer_str(&src(8192)), Err(NestingLimit));
    let grouped = format!(
        r"let id = \x. x in ({}) {}true",
        "id ".repeat(40),
        "id ".repeat(40)
    );
    assert_eq!(infer_str(&grouped), Err(NestingLimit));
}
