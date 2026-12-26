view type H(r: &mut u32)
view type O(h: H, n: u32)
fn g(h: H) { *h.r := 5 }
fn main() -> u32 {
    mut x: u32 = 1
    o = O(h: H(r: &mut x), n: 0)
    q = &*o.h.r
    g(o.h)
    *q
}
