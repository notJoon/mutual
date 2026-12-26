view type H(r: &mut u32)
fn g(h: H) { *h.r := 5 }
fn main() -> u32 {
    mut x: u32 = 1
    h = H(r: &mut x)
    q = &*h.r
    g(h)
    *q
}
