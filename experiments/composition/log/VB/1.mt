-- pair: VB
-- expect: 42
struct P { a: u32, b: u32 }
fn larger(p: &P) -> &u32 from p {
    if p.a < p.b {
        &p.b
    } else {
        &p.a
    }
}
fn main() -> u32 {
    x = box(P(a: 40, b: 3))
    y = box(P(a: 1, b: 2))
    r = larger(&*x)
    s = larger(&*y)
    *r + *s
}
