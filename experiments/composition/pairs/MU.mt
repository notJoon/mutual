-- pair: MU
-- expect: 42
fn rotate(t: &mut (u32, u32)) {
    (a, b) = *t
    *t := (b, a + b)
}
fn main() -> u32 {
    mut t = (6, 12)
    rotate(&mut t)
    rotate(&mut t)
    (x, y) = t
    x + y - 6
}
