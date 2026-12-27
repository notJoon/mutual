-- rule 39: only a closure that captures nothing is a `fn` pointer
fn main() -> u32 { k: u32 = 1; f: fn (u32 -> u32) = x -> x + k; f(1) }
