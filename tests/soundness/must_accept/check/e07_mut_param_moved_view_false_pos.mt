struct P { a: u32, b: u32 }
fn f(p: &mut P) -> u32 {
    x = p.a
    q = p
    q.b := x
    x
}
fn main() -> u32 {
    mut p = P(a: 1, b: 2)
    f(&mut p)
}
