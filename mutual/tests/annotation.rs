//! A type annotation `(e : T)` is transparent: a program behaves as if the annotation were
//! not written, and every diagnostic points at the same source text as for the plain program.
use mutual::{check, eval, Diagnostic};

/// Checks and runs `src`, returning the output or the first diagnostic with the text it covers.
fn outcome(src: &str) -> Result<String, (String, String, String)> {
    let report = |d: &Diagnostic| {
        let text = d.span.map_or("", |s| &src[s]).to_string();
        (format!("{:?}", d.kind), d.message.clone(), text)
    };
    let program = check(src).map_err(|errors| report(&errors[0]))?;
    let mut out = Vec::new();
    eval(&program, &mut out).map_err(|e| report(&e))?;
    Ok(String::from_utf8(out).unwrap())
}

/// Asserts that the annotated and plain sources have the same outcome, and that it is `expect`.
fn transparent(annotated: &str, plain: &str, accepted: bool) {
    let (a, p) = (outcome(annotated), outcome(plain));
    assert_eq!(a, p, "annotated:\n{annotated}\nplain:\n{plain}");
    assert_eq!(a.is_ok(), accepted, "{a:?}");
}

const DECLS: &str = "struct P { n: u8 }
impl P {
    fn peek(&self) -> u8 { self.n }
    fn set(&mut self, v: u8) { self.n := v }
}
fn take(b: Box<u8>) -> u8 { unbox(b) }
fn bump(r: &mut i32) { *r := *r + 1 }
";

fn both(annotated_body: &str, plain_body: &str, accepted: bool) {
    transparent(
        &format!("{DECLS}fn main() {{\n{annotated_body}\n}}"),
        &format!("{DECLS}fn main() {{\n{plain_body}\n}}"),
        accepted,
    );
}

#[test]
fn moving_out_of_an_index_points_at_the_index() {
    both(
        "a = [box(1u8)]\nx = (a[0] : Box<u8>)",
        "a = [box(1u8)]\nx = a[0]",
        false,
    );
    both(
        "a = [box(1u8)]\nprint(take((a[0] : Box<u8>)))",
        "a = [box(1u8)]\nprint(take(a[0]))",
        false,
    );
    both(
        "a = [box(1u8)]\nprint(take(((a[0] : Box<u8>) : Box<u8>)))",
        "a = [box(1u8)]\nprint(take(a[0]))",
        false,
    );
    both(
        "a = [box(1u8)]\nmatch (a[0] : Box<u8>) { y -> print(take(y)) }",
        "a = [box(1u8)]\nmatch a[0] { y -> print(take(y)) }",
        false,
    );
}

#[test]
fn uninitialized_bases_point_at_the_base() {
    both(
        "mut u: (i32, i32)\nprint((u : (i32, i32)).0)",
        "mut u: (i32, i32)\nprint(u.0)",
        false,
    );
    both(
        "mut a: [i32; 2]\nprint((a : [i32; 2])[0])",
        "mut a: [i32; 2]\nprint(a[0])",
        false,
    );
    both(
        "mut u: i32\nprint(1 + (u : i32))",
        "mut u: i32\nprint(1 + u)",
        false,
    );
}

#[test]
fn moved_values_point_at_the_value() {
    both(
        "b = box(1u8)\nc = b\nprint((b : Box<u8>))",
        "b = box(1u8)\nc = b\nprint(b)",
        false,
    );
    both(
        "b = box(1u8)\nc = b\nmut x = box(2u8)\nx := (b : Box<u8>)",
        "b = box(1u8)\nc = b\nmut x = box(2u8)\nx := b",
        false,
    );
    both(
        "a = [box(1u8)]\nc = a\nfor x in (a : [Box<u8>; 1]) { print(take(x)) }",
        "a = [box(1u8)]\nc = a\nfor x in a { print(take(x)) }",
        false,
    );
}

#[test]
fn annotated_places_can_be_borrowed() {
    both(
        "b = box(1u8)\nr = &(b : Box<u8>)\nprint(r)",
        "b = box(1u8)\nr = &b\nprint(r)",
        true,
    );
    both(
        "mut p = P { n: 1 }\nprint((p : P).peek())\n(p : P).set(2)\nprint(p)",
        "mut p = P { n: 1 }\nprint(p.peek())\np.set(2)\nprint(p)",
        true,
    );
}

#[test]
fn annotated_view_arguments_are_reborrowed() {
    both(
        "mut n = 1i32\nr = &mut n\nbump((r : &mut i32))\nbump(r)\nprint(n)",
        "mut n = 1i32\nr = &mut n\nbump(r)\nbump(r)\nprint(n)",
        true,
    );
}

#[test]
fn runtime_errors_point_at_the_inner_expression() {
    both(
        "a = [1u8]\nmut i = 0usize\ni := 3\nprint(a[(i : usize)])",
        "a = [1u8]\nmut i = 0usize\ni := 3\nprint(a[i])",
        false,
    );
    both(
        "x = 127i8\nprint((x + 1i8 : i8))",
        "x = 127i8\nprint(x + 1i8)",
        false,
    );
}
