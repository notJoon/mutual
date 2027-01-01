//! Each piece of surface sugar gets the verdict and output of its spelled-out expansion.
mod common;

use common::Stop;

#[derive(Debug, PartialEq)]
enum Verdict {
    Prints(&'static str),
    Fails,
    Rejects,
}

use Verdict::*;

/// A program with `$` where the sugar or its expansion goes, and the verdict both must get.
struct Pair {
    name: &'static str,
    program: &'static str,
    sugar: &'static str,
    expansion: &'static str,
    verdict: Verdict,
}

const RECORD: &str = "struct P { a: u8, b: bool }\nfn mk() -> P { P { a: 1, b: true } }\n";

const GENERIC: &str = "struct Point { x: u8 }\nstruct G<t> { f: t -> u8, n: u8 }\n\
                       fn mk() -> G<Point> { G { f: p -> p.x, n: 1 } }\n";

const POLY: &str = "struct S { f: for<a> a -> a, n: u8 }\nfn mk() -> S { S { f: x -> x, n: 1 } }\n";

// The expansion of `S { listed, ..base }` evaluates the listed fields, then `base`, and has the
// type of `base`, type arguments included.
const PAIRS: &[Pair] = &[
    Pair {
        name: "update from a place",
        program: "$RECORD fn main() { p = mk(); print($) }",
        sugar: "P { a: 2, ..p }",
        expansion: "P { a: 2, b: p.b }",
        verdict: Prints("P { a: 2, b: true }\n"),
    },
    Pair {
        name: "update from an annotated place",
        program: "struct B { a: Box<u8>, b: Box<u8> }\n\
                  fn main() { p = B { a: box(1u8), b: box(2u8) }; q = $; print(p.a); print(q) }",
        sugar: "B { a: box(3u8), ..(p : B) }",
        expansion: "B { a: box(3u8), b: (p : B).b }",
        verdict: Prints("1\nB { a: 3, b: 2 }\n"),
    },
    Pair {
        name: "update from a temporary",
        program: "$RECORD fn main() { print($) }",
        sugar: "P { a: 2, ..mk() }",
        expansion: "{ a = 2u8; P { a: _, b } = mk(); P { a, b } }",
        verdict: Prints("P { a: 2, b: true }\n"),
    },
    Pair {
        name: "generic update from a place",
        program: "struct G<t> { v: t, n: u8 }\n\
                  fn main() { g = G { v: 1u8, n: 2 }; print($) }",
        sugar: "G { n: 3, ..g }",
        expansion: "G { n: 3, v: g.v }",
        verdict: Prints("G { v: 1, n: 3 }\n"),
    },
    Pair {
        name: "generic update that changes a type argument",
        program: "struct G<t> { v: t, n: u8 }\n\
                  fn main() { g = G { v: 1u8, n: 2 }; print($) }",
        sugar: "G { v: true, ..g }",
        expansion: "(G { v: true, n: g.n } : G<u8>)",
        verdict: Rejects,
    },
    Pair {
        name: "generic update from a temporary that changes a type argument",
        program: "struct G<t> { v: t, n: u8 }\n\
                  fn mk() -> G<u8> { G { v: 1, n: 2 } }\n\
                  fn main() { print($) }",
        sugar: "G { v: true, ..mk() }",
        expansion: "{ v = true; g: G<u8> = mk(); G { v: _, n } = g; (G { v, n } : G<u8>) }",
        verdict: Rejects,
    },
    Pair {
        name: "phantom update that keeps the brand",
        program: "copy struct Id<b> { i: u8 }\n\
                  fn same<a>(x: Id<a>) -> Id<a> { $ }\n\
                  fn main() { print(same(Id { i: 4 }).i) }",
        sugar: "Id { ..x }",
        expansion: "(Id { i: x.i } : Id<a>)",
        verdict: Prints("4\n"),
    },
    Pair {
        name: "phantom update that changes the brand",
        program: "copy struct Id<b> { i: u8 }\n\
                  fn change<a, b>(x: Id<a>) -> Id<b> { $ }\n\
                  fn main() {}",
        sugar: "Id { ..x }",
        expansion: "(Id { i: x.i } : Id<a>)",
        verdict: Rejects,
    },
    Pair {
        name: "generic update from a place with an expected type",
        program: "$GENERIC fn main() { g = mk(); a: G<Point> = $; print((a.f)(Point { x: 5 })) }",
        sugar: "G { f: p -> p.x + 1, ..g }",
        expansion: "G { f: p -> p.x + 1, n: g.n }",
        verdict: Prints("6\n"),
    },
    Pair {
        name: "generic update from a temporary with an expected type",
        program: "$GENERIC fn main() { a: G<Point> = $; print((a.f)(Point { x: 5 })) }",
        sugar: "G { f: p -> p.x + 1, ..mk() }",
        expansion: "{ f: Point -> u8 = p -> p.x + 1; G { f: _, n } = mk(); G { f, n } }",
        verdict: Prints("6\n"),
    },
    Pair {
        name: "polymorphic field updated from a place",
        program: "$POLY fn main() { s = mk(); u = $; print((u.f)(true)); print(u.n) }",
        sugar: "S { f: x -> x, ..s }",
        expansion: "S { f: x -> x, n: s.n }",
        verdict: Prints("true\n1\n"),
    },
    Pair {
        name: "polymorphic field updated from a temporary",
        program: "$POLY fn main() { u = $; print((u.f)(true)); print(u.n) }",
        sugar: "S { f: x -> x, ..mk() }",
        expansion: "{ f: for<a> a -> a = x -> x; S { f: _, n } = mk(); S { f, n } }",
        verdict: Prints("true\n1\n"),
    },
    Pair {
        name: "update under a type variable named like the struct",
        program: "struct T { a: u8, b: u8 }\n\
                  fn g<T>(t: T) -> u8 { s = T { a: 1, b: 2 }; q = $; q.b }\n\
                  fn main() { print(g(true)) }",
        sugar: "T { a: 3, ..s }",
        expansion: "T { a: 3, b: s.b }",
        verdict: Prints("2\n"),
    },
    Pair {
        name: "update from a temporary under a type variable named like a field type",
        program: "struct U { a: u8 }\nstruct T { u: U, b: u8 }\n\
                  fn mk() -> T { T { u: U { a: 1 }, b: 2 } }\n\
                  fn g<U>(t: U) -> u8 { q = $; q.b + q.u.a }\n\
                  fn main() { print(g(true)) }",
        sugar: "T { b: 5, ..mk() }",
        expansion: "{ b = 5u8; T { u, b: _ } = mk(); T { u, b } }",
        verdict: Prints("6\n"),
    },
    Pair {
        name: "compound assignment",
        program: "fn main() { mut a = [1u8, 2u8]; i = 1usize; $; print(a) }",
        sugar: "a[i] += 2",
        expansion: "a[i] := a[i] + 2",
        verdict: Prints("[1, 4]\n"),
    },
    Pair {
        name: "compound assignment with an annotated index",
        program: "fn main() { mut a = [1u8, 2u8]; i = 1usize; $; print(a) }",
        sugar: "a[(i : usize)] += 2",
        expansion: "a[(i : usize)] := a[(i : usize)] + 2",
        verdict: Prints("[1, 4]\n"),
    },
    Pair {
        name: "compound assignment with a call in its index",
        program: "fn i() -> usize { print(0u8); 1 }\n\
                  fn main() { mut a = [1u8, 2u8]; $; print(a) }",
        sugar: "a[i()] += 2",
        expansion: "{ j = i(); a[j] := a[j] + 2 }",
        verdict: Prints("0\n[1, 4]\n"),
    },
    Pair {
        name: "compound assignment to an annotated place",
        program: "fn main() { mut x = 1i32; $; print(x) }",
        sugar: "(x : i32) += 1",
        expansion: "x := x + 1",
        verdict: Prints("2\n"),
    },
    Pair {
        name: "compound assignment to a field of an annotated place",
        program: "$RECORD fn main() { mut p = mk(); $; print(p) }",
        sugar: "(p : P).a += 1",
        expansion: "p.a := p.a + 1",
        verdict: Prints("P { a: 2, b: true }\n"),
    },
    Pair {
        name: "store to a field of an annotated place",
        program: "$RECORD fn main() { mut p = mk(); $; print(p) }",
        sugar: "(p : P).a := 2",
        expansion: "p.a := 2",
        verdict: Prints("P { a: 2, b: true }\n"),
    },
    Pair {
        name: "compound assignment that overflows",
        program: "fn main() { mut x = 255u8; $; print(x) }",
        sugar: "x += 1",
        expansion: "x := x + 1",
        verdict: Fails,
    },
    Pair {
        name: "binding annotation",
        program: "fn main() { $; print(unbox(x)) }",
        sugar: "x: Box<u8> = box(1u8)",
        expansion: "x = (box(1u8) : Box<u8>)",
        verdict: Prints("1\n"),
    },
    Pair {
        name: "binding annotation closed by `>=`",
        program: "fn main() { $; print(unbox(unbox(x))) }",
        sugar: "x: Box<Box<u8>>= box(box(1u8))",
        expansion: "x = (box(box(1u8)) : Box<Box<u8>>)",
        verdict: Prints("1\n"),
    },
    Pair {
        name: "polymorphic binding annotation",
        program: "fn main() { $; print(f(true)); print(f(1u8)) }",
        sugar: "f: for<a> a -> a = x -> x",
        expansion: "f = (x -> x : for<a> a -> a)",
        verdict: Prints("true\n1\n"),
    },
    Pair {
        name: "field shorthand",
        program: "$RECORD fn main() { a = 7u8; b = false; print($) }",
        sugar: "P { a, b }",
        expansion: "P { a: a, b: b }",
        verdict: Prints("P { a: 7, b: false }\n"),
    },
    Pair {
        name: "record rest",
        program: "$RECORD fn main() { p = mk(); $; print(a) }",
        sugar: "P { a, .. } = p",
        expansion: "P { a, b: _ } = p",
        verdict: Prints("1\n"),
    },
];

fn run(source: &str) -> Verdict {
    match common::run(source) {
        Ok(out) => Prints(out.leak()),
        Err(Stop::Rejected(_)) => Rejects,
        Err(Stop::Failed(_)) => Fails,
    }
}

#[test]
fn sugar_matches_its_expansion() {
    let mut failures = Vec::new();
    for pair in PAIRS {
        let program = pair
            .program
            .replace("$RECORD", RECORD)
            .replace("$GENERIC", GENERIC)
            .replace("$POLY", POLY);
        let sugar = run(&program.replace('$', pair.sugar));
        let expansion = run(&program.replace('$', pair.expansion));
        if sugar != pair.verdict || expansion != pair.verdict {
            failures.push(format!(
                "{}: expected {:?}, the sugar `{}` gives {sugar:?} and the expansion `{}` gives {expansion:?}",
                pair.name, pair.verdict, pair.sugar, pair.expansion
            ));
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}
