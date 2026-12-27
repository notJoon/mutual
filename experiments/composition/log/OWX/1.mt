-- pair: OWX
-- expect: 42
pub struct H { pub last: u32, pub count: u32 }
pub fn last(h: &H) -> &u32 from h.last = &h.last
fn next(p: &out u32, i: u32) {
    *p := i * 7
}
fn main() -> u32 {
    mut h = H(last: 0, count: 0)
    while h.count < 7 {
        next(&out h.last, h.count)
        r = last(&h)
        if *r > 100 {
            break
        }
        h.count := h.count + 1
    }
    *last(&h)
}
