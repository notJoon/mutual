-- pair: PU
-- expect: 42
struct P { a: u32, b: u32 }
fn main() -> u32 {
    mut p = P(a: 1, b: 2)
    (x, y) = (&mut p.a, &mut p.b)
    *x := *x + 9
    *y := *y + 30
    *x := *x + 0
    p.a + p.b
}
