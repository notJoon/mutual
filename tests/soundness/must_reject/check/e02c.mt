struct P { a: u32 }
fn g(r: &mut P, p: P) -> u32 {
    r.a := 9
    p.a
}
fn main() -> u32 {
    mut p = P(a: 3)
    g(&mut p, p)
}
