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
              fn main() { print(id(1u8)); print(id(true)) }" => ["id": "forall a. a -> a", "main": "() -> ()"],
    higher_rank: "fn both(f: forall a. a -> a) -> bool { x = f(1i32); f(true) }" => ["both": "(forall a. a -> a) -> bool"],
    lambda: "fn twice(f: i32 -> i32, x: i32) -> i32 { f(f(x)) }
             fn main() -> i32 { twice(y -> y + 1, 3) }" => ["twice": "(i32 -> i32, i32) -> i32", "main": "() -> i32"],
    sum: "fn sum(n: u32) -> u32 { mut s = 0; mut i = 0; while i < n { i := i + 1; s := s + i }; s }" => ["sum": "u32 -> u32"],
    early_return: "fn f(b: bool) -> u16 { if b { return 1 }; return 2 }" => ["f": "bool -> u16"],
    local_annotation: "fn main() { id = (x -> x : forall a. a -> a); print(id(true)); print(id(1u8)) }" => ["main": "() -> ()"],
    shadow: "fn f() -> bool { mut x: u8; x := 2; x = true; x }" => ["f": "() -> bool"],
    nary: "fn apply(f: (i32, i32) -> i32) -> i32 { (f : (i32, i32) -> i32)(1, 2) }
           fn main() -> i32 { apply((x, y) -> x + y) }" => ["main": "() -> i32"],
    max: "fn f() -> u8 { 255u8 }" => ["f": "() -> u8"],
    min: "fn f() -> i8 { -128i8 }" => ["f": "() -> i8"],
    tuple_arg: "fn f(g: ((i32, i32)) -> bool, p: (i32, i32)) -> bool { g(p) }" => ["f": "(((i32, i32)) -> bool, (i32, i32)) -> bool"],
    builtin_shadow: "fn id<u8>(x: u8) -> u8 { x }\nfn f() -> bool { id(true) }",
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
    diverging_loop: "fn main() -> i32 { loop { return 1 } }",
    unreachable_break: "fn f() -> bool { loop { loop { break }; continue; break } }",
    binding_keeps_returned_scheme: "fn mk() -> forall a. a -> a { x -> x }
        fn f() { g = mk(); print(g(1u8)); print(g(true)) }",
    annotation_recovers_scheme: "fn id<a>(x: a) -> a { x }
        fn f() { g = (id((x -> x : forall b. b -> b)) : forall b. b -> b); print(g(1u8)); print(g(true)) }",
    tuple_subsumption: "fn pass(p: (forall a. a -> a, bool)) -> (forall b. b -> b, bool) { p }",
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
    constant: "fn constant<a,b>(x: a) -> b -> a { y -> x }" => mutual::DiagnosticKind::Ownership, "y -> x",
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
    condition: "fn f(x: i32) -> i32 { if x { 1 } else { 2 } }" => Type(Mismatch), "x",
    unbound: "fn f() -> i32 { g() }" => Type(UnboundVariable), "g",
    trait_decl: "trait S { }" => Lower(LowerKind::Unsupported), "trait S { }",
    reference: "fn f(x: &i32) { }" => Lower(LowerKind::Unsupported), "&i32",
    escape: "fn f() { g = x -> (y -> x : forall a. a -> a) }" => Type(SkolemEscape), "y -> x",
    syntax_error: "fn f() { @ }" => Syntax(syntax::ErrorKind::InvalidToken), "@",
    mono_local: "fn f() { id = x -> x; print(id(true)); print(id(1u8)) }" => Type(Mismatch), "1u8",
    bound: "fn f<a: Eq>() {}" => Lower(LowerKind::Unsupported), "a: Eq",
    arity: "fn add(x, y: i32) -> i32 { x + y }\nfn f() -> i32 { add(1) }" => Type(ArityMismatch), "add(1)",
    too_big: "fn f() -> u8 { 300 }" => Type(IntegerOutOfRange), "300",
    suffix_range: "fn f() { print(256u8) }" => Type(IntegerOutOfRange), "256u8",
    too_small: "fn f() -> i8 { -129i8 }" => Type(IntegerOutOfRange), "-129i8",
    unknown_signature_type: "fn f(x: missing) {}" => Type(UnknownType), "missing",
    unknown_local_type: "fn f() { mut x: missing }" => Type(UnknownType), "missing",
    unrepresentable_literal: "fn f() { x = 9999999999999999999999999999999999999999 }" => Type(IntegerOutOfRange), "9999999999999999999999999999999999999999",
    unknown_suffix: "fn f() { print(1foo) }" => Lower(LowerKind::InvalidSuffix), "1foo",
    double_reference: "fn f(p: &&u8) {}" => Lower(LowerKind::Unsupported), "&&u8",
    mono: "fn f() { h = g -> { x = g(1i32); g(true) } }" => Type(Mismatch),
    bad_annotation: "fn f() { id = (x -> 1i32 : forall a. a -> a) }" => Type(Mismatch),
    pass_constant: "fn g(f: forall a. a -> a) -> i32 { f(1) }
                    fn test() -> i32 { g(x -> 1i32) }" => Type(Mismatch),
    overgeneralize: "fn g(f: forall a. a -> a) -> i32 { f(1) }
                     fn test() -> i32 { id = (x -> x : i32 -> i32); g(id) }" => Type(Mismatch),
    occurs: "fn f() { g = x -> x(x) }" => Type(OccursCheck),
    polymorphic_meta_rejected: "fn test(f: (((forall a. a -> a) -> i32) -> i32) -> i32) -> i32 {
        f((x -> x : forall b. b -> b))
    }" => Type(SkolemEscape),
    predicative_instantiation: "fn id<a>(x: a) -> a { x }
        fn f() { g = id((x -> x : forall b. b -> b)); print(g(1u8)); print(g(true)) }" => Type(Mismatch), "true",
    declared_mut_keeps_polymorphic_type: "fn f() { mut g: forall a. a -> a; g := x -> x; g := (y: i32) -> y + 1 }" => Type(Mismatch), "(y: i32) -> y + 1",
    annotated_mut_keeps_polymorphic_type_on_store: "fn f() { mut g = (x -> x : forall a. a -> a); g := (y: i32) -> y + 1 }" => Type(Mismatch), "(y: i32) -> y + 1",
    let_keeps_outer_meta_monomorphic: "fn test() { h = f -> { g = f; x = g(1i32); g(true) } }" => Type(Mismatch),
    rank_three_wrong_result: "fn f(h: ((forall a. a -> a) -> i32) -> bool) -> bool {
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
    assert_eq!(errors[0].message, "duplicate function definition");
}

#[test]
fn type_at_records_checked_expressions_and_quantified_lambda() {
    use infer::InferredType::{All, Bool, Var};
    let src =
        "fn main() -> bool { id = (x -> x : forall a. a -> a); if true { false } else { true } }";
    let checked = check(src).unwrap();
    use infer::hir::{
        ExprKind::{Ann, Block, If},
        Stmt,
    };
    let Block(stmts, Some(branch)) = &checked.module().functions[0].body.kind else {
        panic!()
    };
    let If(_, yes, _) = &branch.kind else {
        panic!()
    };
    let Stmt::Bind(_, _, annotation) = &stmts[0] else {
        panic!()
    };
    let Ann(lambda, _) = &annotation.kind else {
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
    assert!(matches!(checked.type_at(annotation.id), Some(All(..))));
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
        e.related,
        Some((
            syntax::TextRange::new(11.into(), 12.into()),
            "previous operator here"
        ))
    );
    assert_eq!(e.help, Some("use parentheses to group the operators"));
}

#[test]
fn assignment_to_capture_reports_value_semantics() {
    let errors = check("fn main() { mut n = 0u8; next = () -> { n := n + 1; n } }").unwrap_err();
    assert_eq!(errors[0].kind, Type(NotMutable));
    assert_eq!(
        errors[0].help,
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
    borrowed_receiver: "struct P {}\nimpl P { fn f(&self) {} }" => Lower(LowerKind::Unsupported),"&self",
    repeated_method: "struct P {}\nimpl P { fn f(self) {} }\nimpl P { fn f() {} }" => Type(DuplicateFunction),"f",
}

accepts! {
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
    recursive_quantified_payload: "enum R { End, More(forall a. R) }" => Type(RecursiveType), "R",
    recursive_applied_head: "struct R<R> { next: R<R> }" => Type(RecursiveType),
}

accepts! {
    quantified_parameter_shadows_record: "struct R { x: forall R. R }",
}

accepts! {
    tuple_with_polymorphic_function: "fn pair() -> (forall a. a -> a, bool) { (x -> x, true) }
        fn both() { t = pair(); print(t.0(1u8)); print(t.0(true)) }",
}

accepts! {
    impossible_quantified_payload: "enum Void {}
        enum E { NoVoid(forall a. Void), NoValue(forall a. a), Yes }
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
    capture_constructor_fields: "struct S<t> { v: t, g: (forall b. b -> (b, t), bool) }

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
    capture_function_result: "fn wrap<t>(x: t) -> (forall a. a -> (a, t), bool) { (y -> (y, x), true) }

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

        fn pair() -> (forall a. a -> a, bool) { (x -> x, true) }

        fn main() { t = id(pair()); print(t.0(1u8)); print(t.0(true)) }" => Type(Mismatch), "true",
}

accepts! {
    predicative_tuple_order: "fn two<a>(x: a, y: a) -> a { x }

        fn pair() -> (forall a. a -> a, bool) { (x -> x, true) }

        fn mono() -> (i32 -> i32, bool) { (x -> x, true) }

        fn first() { t = two(pair(), mono()) }

        fn second() { t = two(mono(), pair()) }",
    predicative_tuple_patterns: "fn pair() -> (forall a. a -> a, bool) { (x -> x, true) }

        fn destructure() { (f, _) = pair(); print(f(1u8)); print(f(true)) }

        fn inspect() { match pair() { (f, _) -> { print(f(1u8)); print(f(true)) } } }",
}

rejects! {
    skolem_escape_through_return: "fn main() { f = () -> {
        h = ({ g = x -> x; if true { return g }; g } : forall a. a -> a); loop {}
    } }" => Type(SkolemEscape),
}

rejects! {
    nominal_arg_box: "fn f(x: Box<forall a. a -> a>) -> Box<forall a. a -> a> { x }" => Type(PolymorphicTypeArgument),
    nominal_arg_record: "struct S<t> { v: t }

        fn f(x: S<forall a. a -> a>) -> S<forall a. a -> a> { x }" => Type(PolymorphicTypeArgument),
    nominal_arg_unbox: "fn f(b: Box<forall a. a -> a>) { g = unbox(b); print(g(1u8)); print(g(true)) }

        fn main() {}" => Type(PolymorphicTypeArgument),
    nominal_arg_higher_rank: "fn f(x: Box<(forall a. a -> a) -> i32>) {}" => Type(PolymorphicTypeArgument),
}

accepts! {
    tuple_infers_higher_rank_component: "fn hr(f: forall a. a -> a) -> i32 { f(1) }

        fn main() { t = (hr, 1i32); print(t.0(x -> x)) }",
}

accepts! {
    sigma_block_tail: "fn id<a>(x: a) -> a { x }

        fn main() { g = { (id) }; print(g(1u8)); print(g(true)) }",
    sigma_if_branches: "fn id<a>(x: a) -> a { x }

        fn main() { g = if true { id } else { id }; print(g(1u8)); print(g(true)) }",
    sigma_match_branches: "fn id<a>(x: a) -> a { x }

        fn main() { g = match true { true -> id, false -> id }; print(g(1u8)); print(g(true)) }",
    sigma_higher_rank_branches: "fn hr(f: forall a. a -> a) -> i32 { f(1) }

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
    annotated_mut_keeps_polymorphic_type: "fn main() { mut g = (x -> x : forall a. a -> a); print(g(1u8)); print(g(true)); g := y -> y }",
}

rejects! {
    inferred_mut_shares_instantiation: "fn id<a>(x: a) -> a { x }

        fn main() { mut g = id; print(g(1i32)); print(g(true)) }" => Type(Mismatch), "true",
}
