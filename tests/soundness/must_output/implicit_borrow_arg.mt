-- expect: 42
fn id(p: &u32) -> u32 = *p
fn main() -> u32 { x: u32 = 41; id(x) + 1 }
