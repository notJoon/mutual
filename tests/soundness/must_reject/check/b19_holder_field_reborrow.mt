view struct H { r: &mut u32 }
fn main() -> u32 {
    mut x: u32 = 1
    h = H(r: &mut x)
    q = &*h.r
    s = h.r
    *s := 5
    *q
}
