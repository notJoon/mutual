view struct H { r: &mut u32 }
fn w(r: &mut u32) { *r := 5 }
fn main() -> u32 {
    mut x: u32 = 1
    h = H(r: &mut x)
    q = &*h.r
    w(&mut h.r)
    *q
}
