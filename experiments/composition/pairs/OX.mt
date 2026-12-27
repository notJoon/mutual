-- pair: OX
-- expect: 42
pub struct H { pub a: u32, pub b: u32 }
pub fn split(h: &H, dst: &out u32) -> &u32 from h.a {
    *dst := h.b
    &h.a
}
fn main() -> u32 {
    mut h = H(a: 40, b: 2)
    mut n: u32 = 0
    r = split(&h, &out n)
    h.b := 0
    *r + n + h.b
}
