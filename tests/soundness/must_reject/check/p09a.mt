view struct H { r: &mut u32 }
fn use_h(h: H) { *h.r := 7 }
fn bad(h: H) -> u32 { q: &u32 = &*h.r; use_h(h); *q }
fn main() -> u32 { mut x: u32 = 1; bad(H(r: &mut x)) }
