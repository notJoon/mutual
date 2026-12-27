-- pair: WX
-- expect: 42
pub struct H { pub step: u32, pub total: u32 }
pub fn step_of(h: &H) -> &u32 from h.step = &h.step
fn main() -> u32 {
    mut h = H(step: 6, total: 0)
    s = step_of(&h)
    mut i: u32 = 0
    while i < 7 {
        h.total := h.total + *s
        i := i + 1
    }
    h.total
}
