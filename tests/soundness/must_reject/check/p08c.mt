view struct H { r: &mut u32 }
fn al(h: H, q: &u32) -> u32 { *h.r := 5; *q }
fn main() -> u32 { mut x: u32 = 1; h: H = H(r: &mut x); r: &u32 = &*h.r; al(h, r) }
