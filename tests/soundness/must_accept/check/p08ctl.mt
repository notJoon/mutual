fn both(p: &mut u32, q: &u32) -> u32 { *p := 5; *q }
fn main() -> u32 { mut x: u32 = 1; p = &mut x; y: u32 = 2; r = &y; both(&mut p, r) }
