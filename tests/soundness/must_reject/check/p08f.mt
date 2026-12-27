view struct H { r: &mut u32 }
fn both(p: &mut u32, q: &u32) -> u32 { *p := 5; *q }
fn main() -> u32 { mut x: u32 = 1; h: H = H(r: &mut x); r: &u32 = &*h.r; f: fn ((&mut u32, &u32) -> u32) = both; f(&mut h.r, r) }
