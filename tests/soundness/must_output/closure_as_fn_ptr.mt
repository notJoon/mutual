-- expect: 84
fn mk() -> fn (u32 -> u32) = x -> x * 2
fn main() -> u32 { f: fn (u32 -> u32) = x -> x + 1; g = mk(); f(41) + g(21) }
