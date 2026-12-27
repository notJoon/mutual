-- pair: VU
-- expect: 42
struct P { a: u32, b: u32 }
fn both(p: &P) -> (&u32, &u32) from p {
    (&p.b, &p.a)
}
fn main() -> u32 {
    p = P(a: 2, b: 40)
    (x, y) = both(&p)
    *x + *y
}
