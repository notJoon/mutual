view struct H { r: &mut u32 }
fn use_h(h: H) { *h.r := 7 }
fn main() -> u32 { mut x: u32 = 1; h: H = H(r: &mut x); q: &u32 = &*h.r; v = *q; use_h(h); v }
