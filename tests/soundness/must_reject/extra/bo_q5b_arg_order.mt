struct P { a: u32 }
fn g(r: &P, p: P) -> u32 { r.a + p.a }
fn main() -> u32 {
    p = P(a: 3)
    g(&p, p)
}
