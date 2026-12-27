fn both(p: &mut u32, q: &u32) -> u32 { *p := 5; *q }
fn main() -> u32 { mut x: u32 = 1; p = &mut x; r = &*p; f: fn ((&mut u32, &u32) -> u32) = both; f(&mut p, r) }
