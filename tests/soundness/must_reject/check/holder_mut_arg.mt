view struct H { r: &mut u32 }
fn both(h: &mut H, q:&u32) -> u32 { *h.r := 5; *q }
fn main() -> u32 { mut x:u32 = 1; mut h = H(r: &mut x); r = &*h.r; both(&mut h, r) }
