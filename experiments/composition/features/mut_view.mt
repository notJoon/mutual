fn bump(p: &mut u32) { *p := *p + 1 }
fn main() -> u32 { mut x: u32 = 41; bump(&mut x); x }
