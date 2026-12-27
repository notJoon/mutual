-- pair: UX
-- expect: 42
pub struct H { pub a: u32, pub b: u32, pub n: u32 }
pub fn both(h: &H) -> (&u32, &u32) from h.a, h.b = (&h.a, &h.b)
fn main() -> u32 {
    mut h = H(a: 30, b: 10, n: 0)
    (x, y) = both(&h)
    h.n := 2
    *x + *y + h.n
}
