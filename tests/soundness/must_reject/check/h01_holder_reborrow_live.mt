view struct H { r: &u32 }
fn main() -> u32 {
    mut x: u32 = 1
    h = H(r: &x)
    q = &*h.r
    x := 2
    *q
}
