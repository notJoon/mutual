-- pair: OBX
-- expect: 42
pub struct H { pub cell: Box<u32>, pub n: u32 }
pub fn slot(h: &H) -> &u32 from h.cell = &*h.cell
fn init(p: &out u32) {
    *p := 40
}
fn main() -> u32 {
    mut h = H(cell: box(0), n: 2)
    init(&out *h.cell)
    r = slot(&h)
    *r + h.n
}
