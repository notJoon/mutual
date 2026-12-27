-- expect: 42
fn add1(x: u32) -> u32 = x + 1
fn main() -> u32 { f: fn (u32 -> u32) = add1; f(41) }
