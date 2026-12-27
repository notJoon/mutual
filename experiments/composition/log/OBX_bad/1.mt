-- pair: OBX_bad
-- expect: reject
-- why: The Box contents are rewritten through &out while the view returned by slot is live.
pub struct H { pub cell: Box<u32>, pub n: u32 }
pub fn slot(h: &H) -> &u32 from h.cell = &*h.cell
fn init(p: &out u32) {
    *p := 40
}
fn main() -> u32 {
    mut h = H(cell: box(0), n: 2)
    r = slot(&h)
    init(&out *h.cell)
    *r + h.n
}
