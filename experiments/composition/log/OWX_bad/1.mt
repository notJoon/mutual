-- pair: OWX_bad
-- expect: reject
-- why: A view of h.last taken before the loop stays live while the loop overwrites that field through &out.
pub struct H { pub last: u32, pub count: u32 }
pub fn last(h: &H) -> &u32 from h.last = &h.last
fn next(p: &out u32, i: u32) {
    *p := i * 7
}
fn main() -> u32 {
    mut h = H(last: 0, count: 0)
    r0 = last(&h)
    while h.count < 7 {
        next(&out h.last, h.count)
        r = last(&h)
        if *r > 100 {
            break
        }
        h.count := h.count + 1
    }
    *r0
}
