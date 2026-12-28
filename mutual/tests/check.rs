use infer::ErrorKind::*;
use mutual::{
    check,
    DiagnosticKind::{Lower, Syntax, Type},
    LowerKind,
};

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
    ($($case:ident: $src:literal => $kind:expr, $mark:literal),* $(,)?) => {$(
        #[test]
        fn $case() {
            let src = $src;
            let errors = check(src).unwrap_err();
            let start = src.rfind($mark).unwrap();
            assert!(errors.iter().any(|e| e.kind == $kind && usize::from(e.span.start()) == start
                && &src[e.span] == $mark && !e.message.is_empty()), "{errors:?}");
        }
    )*};
}

rejects! {
    ambiguous: "// 한글\nfn f() { x = 1 }" => Type(AmbiguousInteger), "1",
    integer_bool: "fn f() -> bool { 1 }" => Type(Mismatch), "1",
    widening: "fn f(x: i32) -> i64 { x }" => Type(Mismatch), "x",
    immutable: "fn f() { x = 1i32; x := 2i32 }" => Type(NotMutable), "x",
    outside: "fn f() { break }" => Type(BreakOutsideLoop), "break",
    condition: "fn f(x: i32) -> i32 { if x { 1 } else { 2 } }" => Type(Mismatch), "x",
    unbound: "fn f() -> i32 { g() }" => Type(UnboundVariable), "g",
    structure: "struct S { }" => Lower(LowerKind::Unsupported), "struct S { }",
    reference: "fn f(x: &i32) { }" => Lower(LowerKind::Unsupported), "&i32",
    escape: "fn f() { g = x -> (y -> x : forall a. a -> a) }" => Type(SkolemEscape), "y -> x",
    syntax_error: "fn f() { @ }" => Syntax(syntax::ErrorKind::InvalidToken), "@",
    mono_local: "fn f() { id = x -> x; print(id(true)); print(id(1u8)) }" => Type(Mismatch), "1u8",
    bound: "fn f<a: Ord>() {}" => Lower(LowerKind::Unsupported), "a: Ord",
}

accepts! {
    nary: "fn apply(f: (i32, i32) -> i32) -> i32 { (f : (i32, i32) -> i32)(1, 2) }
           fn main() -> i32 { apply((x, y) -> x + y) }" => ["main": "() -> i32"],
    max: "fn f() -> u8 { 255u8 }" => ["f": "() -> u8"],
    min: "fn f() -> i8 { -128i8 }" => ["f": "() -> i8"],
    tuple_arg: "fn f(g: ((i32, i32)) -> bool, p: (i32, i32)) -> bool { g(p) }" => ["f": "(((i32, i32)) -> bool, (i32, i32)) -> bool"],
}

rejects! {
    arity: "fn add(x, y: i32) -> i32 { x + y }\nfn f() -> i32 { add(1) }" => Type(ArityMismatch), "add(1)",
    too_big: "fn f() -> u8 { 300 }" => Type(IntegerOutOfRange), "300",
    suffix_range: "fn f() { print(256u8) }" => Type(IntegerOutOfRange), "256u8",
    too_small: "fn f() -> i8 { -129i8 }" => Type(IntegerOutOfRange), "-129i8",
}

rejects! {
    unknown_suffix: "fn f() { print(1foo) }" => Lower(LowerKind::InvalidSuffix), "1foo",
}

#[test]
fn duplicate_function_points_to_second_name() {
    let src = "fn main() -> u8 { 1 }\nfn main() -> u8 { 2 }";
    let errors = check(src).unwrap_err();
    assert_eq!(errors.len(), 1);
    assert_eq!(
        usize::from(errors[0].span.start()),
        src.rfind("main").unwrap()
    );
    assert_eq!(&src[errors[0].span], "main");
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
    let infer::hir::ExprKind::Lam(_, body) = &lambda.kind else {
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
    assert_eq!(usize::from(e.span.start()), 15);
    assert_eq!(
        e.related,
        Some((
            syntax::TextRange::new(11.into(), 12.into()),
            "previous operator here"
        ))
    );
    assert_eq!(e.help, Some("use parentheses to group the operators"));
}
