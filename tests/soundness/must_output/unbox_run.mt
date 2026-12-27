struct P { a: u32, b: u32 }
fn g(p: P) -> u32 { p.a * 10 + p.b }
fn main() -> u32 {
    k = box(P(a: 4, b: 2))
    p = unbox(k)
    g(p)
}
