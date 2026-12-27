view struct H { r: &mut u32 }
fn main() -> u32 {
    mut x: u32 = 1
    h = H(r: &mut x)
    q = &*h.r
    w = h
    *w.r := 5
    *q
}
