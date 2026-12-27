view struct H { r: &mut u32 }
fn main() -> u32 {
    mut x: u32 = 1
    a = &mut x
    q = &*a
    h = H(r: a)
    *h.r := 5
    *q
}
