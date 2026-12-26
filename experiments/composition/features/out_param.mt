fn init(p: &out u32) { *p := 42 }
fn main() -> u32 { mut x: u32 = 0; init(&out x); x }
