-- rule 32: an arrow is a bound, not a type
fn apply(f: u32 -> u32, x: u32) -> u32 = f(x)
fn main() -> u32 { 0 }
