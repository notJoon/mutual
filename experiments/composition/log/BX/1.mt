-- pair: BX
-- expect: 42
pub struct H { pub a: Box<u32>, pub n: u32 }
pub fn inner(h: &H) -> &u32 from h.a = &*h.a
fn main() -> u32 {
    mut h = H(a: box(40), n: 0)
    r = inner(&h)
    h.n := 2
    *r + h.n
}
