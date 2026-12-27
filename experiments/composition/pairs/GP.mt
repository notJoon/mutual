-- pair: GP
-- expect: 42
struct P { a: u32, b: u32 }
fn swap<t: Copy>(x: &mut t, y: &mut t) {
    tx = *x
    *x := *y
    *y := tx
}
fn main() -> u32 {
    mut p = P(a: 2, b: 4)
    swap(&mut p.a, &mut p.b)
    p.a * 10 + p.b
}
