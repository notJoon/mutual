view struct H { r: &mut u32 }
fn g(h: H, b: &u32) -> u32 { *h.r := 5; *b }
fn main() -> u32 {
    mut x: u32 = 1
    h = H(r: &mut x)
    g(h, &*h.r)
}
