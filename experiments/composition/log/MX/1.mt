-- pair: MX
-- expect: 42
pub struct H { pub a: u32, pub b: u32 }
pub fn a_mut(h: &mut H) -> &mut u32 from h.a {
    &mut h.a
}
fn main() -> u32 {
    mut h = H(a: 1, b: 2)
    r = a_mut(&mut h)
    *r := *r + 39
    *r + h.b
}
