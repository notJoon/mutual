fn two(a: &out u32, b: &out u32) { *a := 1; *b := 2 }
fn main() -> u32 { mut x: u32 = 0; two(&out x, &out x); x }
