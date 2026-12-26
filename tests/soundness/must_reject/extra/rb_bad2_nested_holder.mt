view type H(r: &u32)
view type HH(h: H)
fn main() -> u32 {
    mut x: u32 = 1
    hh = HH(h: H(r: &x))
    q = &*hh.h.r
    x := 2
    *q
}
