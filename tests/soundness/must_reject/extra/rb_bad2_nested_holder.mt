view struct H { r: &u32 }
view struct HH { h: H }
fn main() -> u32 {
    mut x: u32 = 1
    hh = HH(h: H(r: &x))
    q = &*hh.h.r
    x := 2
    *q
}
