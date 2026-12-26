fn fill(o: &out u32) { *o := 3 }
fn main() -> u32 { mut x: u32
 fill(&out x)
 x }
