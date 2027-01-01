use infer::ErrorKind::*;
use mutual::{
    check,
    DiagnosticKind::{Lower, Syntax, Type},
    LowerKind,
};

macro_rules! accepts {
    ($($case:ident: $src:literal $(=> [$($name:literal: $ty:literal),+])?),* $(,)?) => {$(
        #[test]
        fn $case() {
            let _program = check($src).unwrap();
            $($(assert_eq!(_program.signature($name), Some($ty));)+)?
        }
    )*};
}

accepts! {
    ord_comparison: "fn lt<a: Ord>(x, y: a) -> bool { x < y }\nfn f() -> bool { lt(true, false) }",
    field_path: "struct P { pair: (u8,bool) }\nfn f() { mut p = P { pair: (0u8,true) }; p.pair.0 := 2 }",
    guard: "fn f(x: bool) -> bool { match x { y if y -> true, _ -> false } }",
    add: "fn add(x, y: i32) -> i32 { x + y }" => ["add": "(i32, i32) -> i32"],
    fact: "fn fact(n: u64) -> u64 { if n == 0 { 1 } else { n * fact(n - 1) } }" => ["fact": "u64 -> u64"],
    parity: "fn even(n: u8) -> bool { if n == 0 { true } else { odd(n - 1) } }
             fn odd(n: u8) -> bool { if n == 0 { false } else { even(n - 1) } }" => ["even": "u8 -> bool", "odd": "u8 -> bool"],
    generic: "fn id<a>(x: a) -> a { x }
              fn main() { print(id(1u8)); print(id(true)) }" => ["id": "for<a> a -> a", "main": "() -> ()"],
    higher_rank: "fn both(f: for<a> a -> a) -> bool { x = f(1i32); f(true) }" => ["both": "(for<a> a -> a) -> bool"],
    lambda: "fn twice(f: i32 -> i32, x: i32) -> i32 { f(f(x)) }
             fn main() -> i32 { twice(y -> y + 1, 3) }" => ["twice": "(i32 -> i32, i32) -> i32", "main": "() -> i32"],
    sum: "fn sum(n: u32) -> u32 { mut s = 0; mut i = 0; while i < n { i := i + 1; s := s + i }; s }" => ["sum": "u32 -> u32"],
    early_return: "fn f(b: bool) -> u16 { if b { return 1 }; return 2 }" => ["f": "bool -> u16"],
    local_annotation: "fn main() { id = (x -> x : for<a> a -> a); print(id(true)); print(id(1u8)) }" => ["main": "() -> ()"],
    shadow: "fn f() -> bool { mut x: u8; x := 2; x = true; x }" => ["f": "() -> bool"],
    nary: "fn apply(f: (i32, i32) -> i32) -> i32 { (f : (i32, i32) -> i32)(1, 2) }
           fn main() -> i32 { apply((x, y) -> x + y) }" => ["main": "() -> i32"],
    max: "fn f() -> u8 { 255u8 }" => ["f": "() -> u8"],
    compound_assignment: "fn f(r: &mut u8, a: &mut [u8; 2]) { *r += 1; a[1] <<= *r }",
    min: "fn f() -> i8 { -128i8 }" => ["f": "() -> i8"],
    tuple_arg: "fn f(g: ((i32, i32)) -> bool, p: (i32, i32)) -> bool { g(p) }" => ["f": "(((i32, i32)) -> bool, (i32, i32)) -> bool"],
    builtin_shadow: "fn id<u8>(x: u8) -> u8 { x }\nfn f() -> bool { id(true) }",
    int_id: "fn f() -> i32 { (x -> x : i32 -> i32)(1) }",
    pass_id: "fn g(f: for<a> a -> a) -> i32 { f(1) }
              fn test() -> i32 { g(x -> x) }",
    specialize: "fn id<a>(x: a) -> a { x }
                 fn g(f: i32 -> i32) -> i32 { f(1) }
                 fn test() -> i32 { g(id) }",
    deep: "fn test(f: for<a> i32 -> a -> a) -> bool {
        g = (f : i32 -> for<b> b -> b); g(0)(false)
    }",
    deep_reverse: "fn test(f: i32 -> for<a> a -> a) -> bool {
        g = (f : for<b> i32 -> b -> b); g(0)(false)
    }",
    meta_split: "fn f() { split = x -> (x : (for<a> a -> a) -> i32);
                          use_it = (split : ((bool -> bool) -> i32) -> (for<b> b -> b) -> i32) }",
    forall_association: "fn f() { g = (x -> y -> y : for<a, b> a -> b -> b); print(g(1u8)(true)) }",
    parentheses: "fn f() { g = (x -> x(1) : (i32 -> bool) -> bool) }",
    annotated_argument_contravariance: "fn f() { g = ((x: i32 -> i32) -> x(1) : (for<a> a -> a) -> i32) }",
    restore_shadowed_binding: "fn f() -> bool { x = true; y = (x -> x)(1i32); x }",
    rank_three: "fn f(h: ((for<a> a -> a) -> i32) -> bool) -> bool {
        h(g -> { t = g(true); g(1i32) })
    }",
    instantiate_between_arguments: "fn f(g: i32 -> for<a> a -> a) -> bool { g(0)(true) }",
    diverging_loop: "fn main() -> i32 { loop { return 1 } }",
    unreachable_break: "fn f() -> bool { loop { loop { break }; continue; break } }",
    binding_keeps_returned_scheme: "fn mk() -> for<a> a -> a { x -> x }
        fn f() { g = mk(); print(g(1u8)); print(g(true)) }",
    annotation_recovers_scheme: "fn id<a>(x: a) -> a { x }
        fn f() { g = (id((x -> x : for<b> b -> b)) : for<b> b -> b); print(g(1u8)); print(g(true)) }",
    tuple_subsumption: "fn pass(p: (for<a> a -> a, bool)) -> (for<b> b -> b, bool) { p }",
}

macro_rules! rejects {
    ($($case:ident: $src:literal => $kind:expr $(, $mark:literal)?),* $(,)?) => {$(
        #[test]
        fn $case() {
            let errors = check($src).unwrap_err();
            rejects!(@assert errors, $src, $kind $(, $mark)?);
        }
    )*};
    (@assert $errors:ident, $src:literal, $kind:expr) => {
        assert_eq!($errors.len(), 1, "{:?}", $errors);
        assert_eq!($errors[0].kind, $kind);
    };
    (@assert $errors:ident, $src:literal, $kind:expr, $mark:literal) => {{
        let start = $src.rfind($mark).unwrap();
        assert!($errors.iter().any(|e| e.kind == $kind && usize::from(e.span.unwrap().start()) == start
            && &$src[e.span.unwrap()] == $mark && !e.message.is_empty()), "{:?}", $errors);
    }};
}

rejects! {
    constant: "fn constant<a,b>(x: a) -> b -> a { y -> x }" => mutual::DiagnosticKind::Ownership, "x",
    nested_match: "enum E { A, B(bool) }\nfn f(x: E) { match x { A -> (), B(true) -> () } }" => Type(NonExhaustive), "match x { A -> (), B(true) -> () }",
    missing_field: "struct P { x: bool }\nfn f() -> P { P {} }" => Type(MissingField), "P {}",
    repeated_field: "struct P { x: bool }\nfn f() -> P { P { x: true, x: false } }" => Type(DuplicateField), "x",
    extra_field: "struct P { x: bool }\nfn f() -> P { P { z: true } }" => Type(UnknownField), "z",
    duplicate_variant: "enum A { X }\nenum B { X }" => Type(DuplicateConstructor), "X",
    recursive_type: "enum T { A(T) }" => Type(RecursiveType), "T",
    refutable: "enum E { A, B(bool) }\nfn f(e: E) { B(x) = e }" => Type(RefutableBinding), "B(x)",
    unknown_method: "struct P {}\nfn f(p: P) { p.m() }" => Type(UnknownMethod), "m",
    ambiguous_receiver: "fn f() { g = x -> x.m() }" => Type(UnknownReceiver), "x",
    ambiguous: "// 한글\nfn f() { x = 1 }" => Type(AmbiguousInteger), "1",
    integer_bool: "fn f() -> bool { 1 }" => Type(Mismatch), "1",
    widening: "fn f(x: i32) -> i64 { x }" => Type(Mismatch), "x",
    immutable: "fn f() { x = 1i32; x := 2i32 }" => Type(NotMutable), "x",
    outside: "fn f() { break }" => Type(BreakOutsideLoop), "break",
    panic_alias_keeps_break_reachable: "fn f() -> bool { stop = panic; loop { stop(); break } }"
        => Type(Mismatch), "loop { stop(); break }",
    panic_alias_requires_initialization: "fn f(c: bool) {
        stop = panic; mut x: i32; if c { x := 1 } else { stop() }; print(x)
    }" => mutual::DiagnosticKind::Ownership, "x",
    condition: "fn f(x: i32) -> i32 { if x { 1 } else { 2 } }" => Type(Mismatch), "x",
    unbound: "fn f() -> i32 { g() }" => Type(UnboundVariable), "g",
    range_outside_for: "fn f() { r = 0..3 }" => Lower(LowerKind::Unsupported), "0..3",
    grouped_range_outside_for: "fn f() { r = (0..3) }" => Lower(LowerKind::Unsupported), "0..3",
    range_without_end: "fn f() { for _ in 0.. {} }" => Lower(LowerKind::Unsupported), "0..",
    range_without_start: "fn f() { for _ in ..3 {} }" => Lower(LowerKind::Unsupported), "..3",
    range_without_bounds: "fn f() { for _ in .. {} }" => Lower(LowerKind::Unsupported), "..",
    trait_decl: "trait S { }" => Lower(LowerKind::Unsupported), "trait S { }",
    escape: "fn f() { g = x -> (y -> x : for<a> a -> a) }" => Type(SkolemEscape), "y -> x",
    syntax_error: "fn f() { @ }" => Syntax(syntax::ErrorKind::InvalidToken), "@",
    mono_local: "fn f() { id = x -> x; print(id(true)); print(id(1u8)) }" => Type(Mismatch), "1u8",
    bound: "fn f<a: Eq>() {}" => Lower(LowerKind::Unsupported), "a: Eq",
    compound_assignment_index_call: "fn i() -> usize { 0 }\nfn f() { mut a = [1u8]; a[i()] += 1 }" => Lower(LowerKind::Unsupported), "a[i()]",
    arity: "fn add(x, y: i32) -> i32 { x + y }\nfn f() -> i32 { add(1) }" => Type(ArityMismatch), "add(1)",
    too_big: "fn f() -> u8 { 300 }" => Type(IntegerOutOfRange), "300",
    suffix_range: "fn f() { print(256u8) }" => Type(IntegerOutOfRange), "256u8",
    too_small: "fn f() -> i8 { -129i8 }" => Type(IntegerOutOfRange), "-129i8",
    unknown_signature_type: "fn f(x: missing) {}" => Type(UnknownType), "missing",
    unknown_local_type: "fn f() { mut x: missing }" => Type(UnknownType), "missing",
    unrepresentable_literal: "fn f() { x = 9999999999999999999999999999999999999999 }" => Type(IntegerOutOfRange), "9999999999999999999999999999999999999999",
    unknown_suffix: "fn f() { print(1foo) }" => Lower(LowerKind::InvalidSuffix), "1foo",
    double_reference: "fn f(p: &&u8) {}" => Type(InvalidView), "&&u8",
    mono: "fn f() { h = g -> { x = g(1i32); g(true) } }" => Type(Mismatch),
    bad_annotation: "fn f() { id = (x -> 1i32 : for<a> a -> a) }" => Type(Mismatch),
    pass_constant: "fn g(f: for<a> a -> a) -> i32 { f(1) }
                    fn test() -> i32 { g(x -> 1i32) }" => Type(Mismatch),
    overgeneralize: "fn g(f: for<a> a -> a) -> i32 { f(1) }
                     fn test() -> i32 { id = (x -> x : i32 -> i32); g(id) }" => Type(Mismatch),
    occurs: "fn f() { g = x -> x(x) }" => Type(OccursCheck),
    polymorphic_meta_rejected: "fn test(f: (((for<a> a -> a) -> i32) -> i32) -> i32) -> i32 {
        f((x -> x : for<b> b -> b))
    }" => Type(SkolemEscape),
    predicative_instantiation: "fn id<a>(x: a) -> a { x }
        fn f() { g = id((x -> x : for<b> b -> b)); print(g(1u8)); print(g(true)) }" => Type(Mismatch), "true",
    declared_mut_keeps_polymorphic_type: "fn f() { mut g: for<a> a -> a; g := x -> x; g := (y: i32) -> y + 1 }" => Type(Mismatch), "(y: i32) -> y + 1",
    annotated_mut_keeps_polymorphic_type_on_store: "fn f() { mut g = (x -> x : for<a> a -> a); g := (y: i32) -> y + 1 }" => Type(Mismatch), "(y: i32) -> y + 1",
    annotated_mut_binding_keeps_polymorphic_type: "fn f() { mut g: for<a> a -> a = x -> x; g := (y: i32) -> y + 1 }" => Type(Mismatch), "(y: i32) -> y + 1",
    let_keeps_outer_meta_monomorphic: "fn test() { h = f -> { g = f; x = g(1i32); g(true) } }" => Type(Mismatch),
    rank_three_wrong_result: "fn f(h: ((for<a> a -> a) -> i32) -> bool) -> bool {
        h(g -> { t = g(1i32); g(true) })
    }" => Type(Mismatch),
    while_condition_break_falls_through: "fn f() -> bool { while { break } {}; }" => Type(Mismatch),
    while_true_can_fall_through: "fn f() -> i32 { while true {}; }" => Type(Mismatch),
}

#[test]
fn duplicate_function_points_to_second_name() {
    let src = "fn main() -> u8 { 1 }\nfn main() -> u8 { 2 }";
    let errors = check(src).unwrap_err();
    assert_eq!(errors.len(), 1);
    assert_eq!(
        usize::from(errors[0].span.unwrap().start()),
        src.rfind("main").unwrap()
    );
    assert_eq!(&src[errors[0].span.unwrap()], "main");
    assert_eq!(
        errors[0].message,
        "function `main` is defined more than once"
    );
}

#[test]
fn type_at_records_checked_expressions_and_quantified_lambda() {
    use infer::InferredType::{All, Bool, Var};
    let src =
        "fn main() -> bool { id = (x -> x : for<a> a -> a); if true { false } else { true } }";
    let checked = check(src).unwrap();
    use infer::hir::{
        ExprKind::{Block, If},
        Stmt,
    };
    let Block(stmts, Some(branch)) = &checked.module().functions[0].body.kind else {
        panic!()
    };
    let If(_, yes, _) = &branch.kind else {
        panic!()
    };
    let Stmt::Bind(_, _, lambda) = &stmts[0] else {
        panic!()
    };
    assert_eq!(checked.type_at(branch.id), Some(&Bool));
    assert_eq!(checked.type_at(yes.id), Some(&Bool));
    let Some(All(binders, _)) = checked.type_at(lambda.id) else {
        panic!("expected a quantified lambda");
    };
    let infer::hir::ExprKind::Lam { body, .. } = &lambda.kind else {
        panic!("expected a lambda");
    };
    assert_eq!(checked.type_at(body.id), Some(&Var(binders[0])));
}

#[test]
fn parse_diagnostic_preserves_previous_operator() {
    let errors = check("fn f() { a < b < c }").unwrap_err();
    let e = &errors[0];
    assert_eq!(
        e.kind,
        mutual::DiagnosticKind::Syntax(syntax::ErrorKind::NonAssociative {
            op: syntax::SyntaxKind::LT
        })
    );
    assert_eq!(usize::from(e.span.unwrap().start()), 15);
    assert_eq!(
        e.notes,
        [(
            syntax::TextRange::new(11.into(), 12.into()),
            "previous operator here".to_owned()
        )]
    );
    assert_eq!(
        e.help.as_deref(),
        Some("use parentheses to group the operators")
    );
}

#[test]
fn assignment_to_capture_reports_value_semantics() {
    let errors = check("fn main() { mut n = 0u8; next = () -> { n := n + 1; n } }").unwrap_err();
    assert_eq!(errors[0].kind, Type(NotMutable));
    assert_eq!(
        errors[0].help.as_deref(),
        Some("closures capture by value; return the new value instead")
    );
}

#[test]
fn lambda_captures_free_locals_through_nested_lambdas() {
    use infer::hir::ExprKind::{Block, Lam};

    let program = check(
        "fn f(x: u8, y: bool) -> () -> () -> u8 {
        () -> { y = x; () -> { print(y); x } }
    }",
    )
    .unwrap();
    let Block(_, Some(outer)) = &program.module().functions[0].body.kind else {
        panic!()
    };
    let Lam { captures, body, .. } = &outer.kind else {
        panic!()
    };
    assert_eq!(captures, &["x"]);
    let Block(_, Some(inner)) = &body.kind else {
        panic!()
    };
    let Lam { captures, .. } = &inner.kind else {
        panic!()
    };
    assert_eq!(captures, &["y", "x"]);
}

#[test]
fn guarded_arm_preserves_nested_missing_witness() {
    let src = "enum E { A, B((bool,bool)) }
fn f(e: E) { match e { A -> (), B((true,_)) -> (), B((_,false)) -> (), B(t) if t.1 -> () } }";
    let errors = check(src).unwrap_err();
    assert_eq!(errors.len(), 1);
    assert_eq!(errors[0].kind, Type(NonExhaustive));
    assert!(errors[0].message.contains("B((false, true))"), "{errors:?}");
}

rejects! {
    ord_call: "fn lt<a: Ord>(x,y: a) -> bool { x <= y }\nfn f() -> bool { lt(box(true),box(false)) }" => Type(Mismatch),"box(true)",
    recursive_wrapper: "struct Inline<a> { x: a }\nenum T { A(Inline<T>) }" => Type(RecursiveType),"T",
    immutable_field: "struct P { x: u8 }\nfn f(p: P) { p.x := 1 }" => Type(NotMutable),"p",
    repeated_method: "struct P {}\nimpl P { fn f(self) {} }\nimpl P { fn f() {} }" => Type(DuplicateFunction),"f",
}

accepts! {
    reference: "fn f(x: &i32) { }",
    borrowed_receiver: "struct P {}\nimpl P { fn f(&self) {} }",
    boxed_wrapper: "struct Indirect<a> { x: Box<a> }\nenum T { A(Indirect<T>) }",
}

accepts! {
    record_context: "struct P {}\nimpl P { fn yes(self) -> bool { true } }\nstruct F<a> { f: a -> bool }\nfn make() -> F<P> { F { f: p -> p.yes() } }",
}

accepts! {
    impossible_payload: "enum Void {}\nenum E { Never(Box<Void>), Yes }\nfn f(e: E) { match e { Yes -> () } }",
}

accepts! {
    bounded_record_method: "struct P<a: Ord> { x: a }\nimpl P<t> { fn before(self, v: t) -> bool { self.x < v } }\nfn f() -> bool { P { x: 1u8 }.before(2) }",
}

rejects! {
    bounded_variant_payload: "enum E<a: Ord> { Wrap(a) }\nfn f() { x = Wrap(box(true)) }" => Type(Mismatch),"box(true)",
}

accepts! {
    match_arms_use_annotated_result: "struct P {}
        impl P { fn ok(self) -> bool { true } }
        fn choose(b: bool) -> P -> bool { match b { true -> p -> p.ok(), false -> _p -> false } }",
}

rejects! {
    recursive_quantified_payload: "enum R { End, More(for<a> R) }" => Type(RecursiveType), "R",
    recursive_applied_head: "struct R<R> { next: R<R> }" => Type(RecursiveType),
}

accepts! {
    quantified_parameter_shadows_record: "struct R { x: for<R> R }",
}

accepts! {
    tuple_with_polymorphic_function: "fn pair() -> (for<a> a -> a, bool) { (x -> x, true) }
        fn both() { t = pair(); print(t.0(1u8)); print(t.0(true)) }",
}

accepts! {
    impossible_quantified_payload: "enum Void {}
        enum E { NoVoid(for<a> Void), NoValue(for<a> a), Yes }
        fn f(e: E) { match e { Yes -> () } }",
}

#[test]
fn exhaustiveness_handles_shared_payload_types() {
    let mut src = String::from("struct S0 {}\n");
    for i in 1..=40 {
        let prev = i - 1;
        src.push_str(&format!("struct S{i} {{ a: S{prev}, b: S{prev} }}\n"));
    }
    src.push_str("fn f(x: S40, b: bool) { match (x,b) { (_,true) -> (), (_,false) -> () } }");
    let (done, result) = std::sync::mpsc::channel();
    std::thread::spawn(move || done.send(check(&src).is_ok()).unwrap());
    assert!(result
        .recv_timeout(std::time::Duration::from_secs(5))
        .unwrap());
}

rejects! {
    capture_constructor_fields: "struct S<t> { v: t, g: (for<b> b -> (b, t), bool) }

fn main() {
  s0 = S { v: (), g: (x -> (x, ()), true) }
  f = w -> {
    mut s = S { v: w, g: (x -> (x, w), true) }
    mut i = 0u8
    while i < 2u8 {
      r = ((s.g).0)(5u8)
      s := S { v: s0.g, g: (x -> (x, (y -> (x, ()), true)), true) }
      z = ((r.1).0)(true)
      print(z.0)
      i := i + 1u8
    }
  }
  f(s0.g)
}" => Type(SkolemEscape),
    capture_function_result: "fn wrap<t>(x: t) -> (for<a> a -> (a, t), bool) { (y -> (y, x), true) }

fn same<t>(p: t, q: t) -> () { () }

fn main() {
  f = w -> {
    mut s = wrap(w)
    mut i = 0u8
    while i < 2u8 {
      r = (s.0)(5u8)
      same(w, wrap(()))
      s := (x -> (x, (y -> (x, ()), true)), true)
      z = ((r.1).0)(true)
      print(z.0)
      i := i + 1u8
    }
  }
  f(wrap(()))
}" => Type(SkolemEscape),
}

rejects! {
    predicative_tuple_instantiation: "fn id<a>(x: a) -> a { x }

        fn pair() -> (for<a> a -> a, bool) { (x -> x, true) }

        fn main() { t = id(pair()); print(t.0(1u8)); print(t.0(true)) }" => Type(Mismatch), "true",
}

accepts! {
    predicative_tuple_order: "fn two<a>(x: a, y: a) -> a { x }

        fn pair() -> (for<a> a -> a, bool) { (x -> x, true) }

        fn mono() -> (i32 -> i32, bool) { (x -> x, true) }

        fn first() { t = two(pair(), mono()) }

        fn second() { t = two(mono(), pair()) }",
    predicative_tuple_patterns: "fn pair() -> (for<a> a -> a, bool) { (x -> x, true) }

        fn destructure() { (f, _) = pair(); print(f(1u8)); print(f(true)) }

        fn inspect() { match pair() { (f, _) -> { print(f(1u8)); print(f(true)) } } }",
}

rejects! {
    skolem_escape_through_return: "fn main() { f = () -> {
        h = ({ g = x -> x; if true { return g }; g } : for<a> a -> a); loop {}
    } }" => Type(SkolemEscape),
}

rejects! {
    nominal_arg_box: "fn f(x: Box<for<a> a -> a>) -> Box<for<a> a -> a> { x }" => Type(PolymorphicTypeArgument),
    nominal_arg_record: "struct S<t> { v: t }

        fn f(x: S<for<a> a -> a>) -> S<for<a> a -> a> { x }" => Type(PolymorphicTypeArgument),
    nominal_arg_unbox: "fn f(b: Box<for<a> a -> a>) { g = unbox(b); print(g(1u8)); print(g(true)) }

        fn main() {}" => Type(PolymorphicTypeArgument),
    nominal_arg_higher_rank: "fn f(x: Box<(for<a> a -> a) -> i32>) {}" => Type(PolymorphicTypeArgument),
}

accepts! {
    tuple_infers_higher_rank_component: "fn hr(f: for<a> a -> a) -> i32 { f(1) }

        fn main() { t = (hr, 1i32); print(t.0(x -> x)) }",
}

accepts! {
    sigma_block_tail: "fn id<a>(x: a) -> a { x }

        fn main() { g = { (id) }; print(g(1u8)); print(g(true)) }",
    sigma_if_branches: "fn id<a>(x: a) -> a { x }

        fn main() { g = if true { id } else { id }; print(g(1u8)); print(g(true)) }",
    sigma_match_branches: "fn id<a>(x: a) -> a { x }

        fn main() { g = match true { true -> id, false -> id }; print(g(1u8)); print(g(true)) }",
    sigma_higher_rank_branches: "fn hr(f: for<a> a -> a) -> i32 { f(1) }

        fn main() { a = if true { hr } else { hr }; b = match true { _ -> hr } }",
}

accepts! {
    mixed_branches_join_either_order: "fn id<a>(x: a) -> a { x }

        fn inc(x: i32) -> i32 { x + 1 }

        fn main() {
            print((if true { id } else { inc })(1i32)); print((if true { inc } else { id })(1i32))
            print((match true { true -> id, _ -> inc })(1i32)); print((match true { true -> inc, _ -> id })(1i32))
        }",
    diverging_branch_keeps_sigma_either_order: "fn id<a>(x: a) -> a { x }

        fn main() {
            g = if true { id } else { return }; h = if true { return } else { id }
            print(g(1u8)); print(g(true)); print(h(1u8)); print(h(true))
        }",
    diverging_branch_literal_joins: "fn f(b: bool) -> u8 {
            x = if b { return 0; 1 } else { 2u8 }; y = match b { true -> { return 0; 1 }, _ -> 2u8 }; x + y
        }",
}

rejects! {
    mixed_branches_are_monomorphic: "fn id<a>(x: a) -> a { x }

        fn inc(x: i32) -> i32 { x + 1 }

        fn f(b: bool) { g = if b { id } else { inc }; print(g(true)) }" => Type(Mismatch), "true",
    polytype_branches_must_agree: "fn id<a>(x: a) -> a { x }

        fn konst<a>(x: a) -> i32 { 1 }

        fn f(b: bool) { g = match b { true -> konst, _ -> id } }" => Type(Mismatch),
}

accepts! {
    inferred_mut_instantiates: "fn id<a>(x: a) -> a { x }

        fn inc(x: i32) -> i32 { x + 1 }

        fn main() { mut g = id; g := inc; print(g(1i32)) }",
    annotated_mut_keeps_polymorphic_type: "fn main() { mut g = (x -> x : for<a> a -> a); print(g(1u8)); print(g(true)); g := y -> y }",
}

rejects! {
    inferred_mut_shares_instantiation: "fn id<a>(x: a) -> a { x }

        fn main() { mut g = id; print(g(1i32)); print(g(true)) }" => Type(Mismatch), "true",
}

#[test]
fn borrowing_a_temporary_names_the_temporary() {
    for (src, mark) in [
        (
            "fn f(p: &(u8, u8)) -> u8 { p.0 }\nfn g() -> u8 { f(&(1u8, 2u8)) }",
            "&(1u8, 2u8)",
        ),
        ("fn g() { r = &box(1u8) }", "&box(1u8)"),
        ("fn g() { for x in &[1u8, 2] { print(x) } }", "&[1u8, 2]"),
    ] {
        let errors = check(src).unwrap_err();
        assert_eq!(errors.len(), 1, "{errors:?}");
        assert!(errors[0].message.contains("temporary"), "{src}: {errors:?}");
        assert_eq!(&src[errors[0].span.unwrap()], mark, "{src}");
    }
}

/// Asserts that `src` is rejected at `mark` with a message and help that tell the user what to do.
fn says(src: &str, kind: mutual::DiagnosticKind, mark: &str, message: &str, help: Option<&str>) {
    let errors = check(src).unwrap_err();
    let e = &errors[0];
    assert_eq!(e.kind, kind, "{src}: {errors:?}");
    assert_eq!(&src[e.span.unwrap()], mark, "{src}: {errors:?}");
    assert!(e.message.contains(message), "{src}: {errors:?}");
    if let Some(help) = help {
        assert!(
            e.help.as_ref().is_some_and(|h| h.contains(help)),
            "{src}: {errors:?}"
        );
    }
}

#[test]
fn mismatches_name_both_types() {
    says(
        "fn f(x: i32) -> i64 { x }",
        Type(Mismatch),
        "x",
        "expected `i64`, found `i32`",
        None,
    );
    says(
        "fn f(a: [u8; 1]) -> [u8; 2] { a }",
        Type(Mismatch),
        "a",
        "expected `[u8; 2]`, found `[u8; 1]`",
        None,
    );
    says(
        "fn f(a: [u8; 2]) -> u8 { a[true] }",
        Type(Mismatch),
        "true",
        "array index must be an integer, found `bool`",
        None,
    );
    says(
        "fn f(r: &i32) -> i32 { r + 1 }",
        Type(Mismatch),
        "r",
        "view",
        Some("`*`"),
    );
    // A shadowed prelude type is qualified even when the module's type does not appear.
    says(
        "struct Option { v: u8 }\nfn f() -> u8 { Some(1u8) }",
        Type(Mismatch),
        "Some(1u8)",
        "expected `u8`, found `prelude::Option<_>`",
        None,
    );
}

#[test]
fn annotating_an_exclusive_view_as_shared_suggests_a_reborrow() {
    says(
        "struct P { n: u8 }
impl P { fn get(&self) -> u8 { self.n } }
fn f(q: &mut P) -> u8 { (q : &P).get() }",
        Type(Mismatch),
        "q",
        "expected `&P`, found `&mut P`",
        Some("&*"),
    );
}

#[test]
fn iterating_an_unknown_or_non_array_value_lists_what_can_be_iterated() {
    says(
        "fn main() { f = a -> { for x in a { print(x) } } }",
        Type(NotIterable),
        "a",
        "its type is not known here",
        Some("nnotate"),
    );
    says(
        "fn main() { for x in 5u8 { print(x) } }",
        Type(NotIterable),
        "5u8",
        "`u8`",
        Some("range"),
    );
    says(
        "fn main() { f = a -> a[0] }",
        Type(Mismatch),
        "a",
        "its type is not known here",
        Some("nnotate"),
    );
}

#[test]
fn a_polymorphic_use_of_an_unannotated_parameter_asks_for_an_annotation() {
    for (src, ty) in [
        (
            "fn app(t: (for<a> a -> a, u8)) -> u8 { t.1 }\nfn main() { k = t -> app(t) }",
            "(for<a> a -> a, u8)",
        ),
        (
            "fn app(f: for<a> a -> a) -> u8 { f(7u8) }\nfn main() { k = f -> app(f) }",
            "for<a> a -> a",
        ),
        (
            "fn app<b>(t: (for<a> a -> a, b)) -> b { t.1 }\nfn main() { k = t -> app(t) }",
            "for<a> a -> a",
        ),
    ] {
        let mark = if src.contains("app(f)") { "f" } else { "t" };
        says(src, Type(SkolemEscape), mark, ty, Some("nnotate"));
        says(src, Type(SkolemEscape), mark, "unannotated", None);
    }
}

#[test]
fn an_unresolved_dereference_asks_for_an_annotation() {
    says(
        "fn main() { f = r -> *r }",
        Type(UnknownReceiver),
        "r",
        "its type is not known here",
        Some("nnotate"),
    );
    says(
        "fn main() { f = r -> print(*r); f(1u8) }",
        Type(Mismatch),
        "r",
        "cannot dereference",
        None,
    );
}

#[test]
fn a_tuple_pattern_mismatch_points_at_the_pattern() {
    says(
        "fn f() { (a, b) = (1u8, 2u8, 3u8) }",
        Type(Mismatch),
        "(a, b)",
        "(u8, u8, u8)",
        None,
    );
}

#[test]
fn assigning_through_a_shared_view_names_the_view() {
    says(
        "fn f(r: &u8) { *r := 1u8 }",
        Type(NotMutable),
        "*r",
        "cannot assign through a shared view of type `&u8`",
        Some("&mut"),
    );
    says(
        "fn main() { set = a -> { a[0] := 7u8 }; arr = [1u8, 2]; set(&arr) }",
        Type(NotMutable),
        "a[0]",
        "cannot assign through a shared view of type `&[u8; 2]`",
        Some("&mut"),
    );
}

#[test]
fn len_names_the_length_operation() {
    says(
        "fn f() { len(5u8) }",
        Type(Mismatch),
        "5u8",
        "cannot take the length of a value of type `u8`",
        None,
    );
    says(
        "fn f() { g = x -> len(x) }",
        Type(Mismatch),
        "x",
        "cannot take the length of `x`: its type is not known here",
        Some("annotate"),
    );
}

#[test]
fn overflowing_array_lengths_report_integer_out_of_range() {
    let size = "999999999999999999999999999999999999";
    for src in [
        format!("fn f(a: [u8; {size}]) {{}}"),
        format!("fn f() {{ a = [1u8; {size}] }}"),
    ] {
        says(
            &src,
            Type(IntegerOutOfRange),
            size,
            "does not fit `usize`",
            None,
        );
    }
}

#[test]
fn deferred_argument_cannot_leak_a_skolem_into_an_outer_parameter() {
    let src = "fn poly(f: for<a> (a -> a) -> ()) {}
        fn main() { bad = y -> poly(x -> { k = t -> (); k(y); k(x) }) }";
    assert_eq!(check(src).unwrap_err()[0].kind, Type(SkolemEscape));
}
