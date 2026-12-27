struct P { a: u32 }
fn eat(p: P) -> u32 { 1 }
fn g(p: P, r: &P) -> u32 {
    x = eat(p)
    x + r.a
}
fn main() -> u32 {
    p = P(a: 3)
    g(p, &p)
}
