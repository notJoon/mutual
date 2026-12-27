-- rule 40: `become` targets a named function or a `fn` pointer, never a closure
fn main() -> u32 = go(3)
fn go(n: u32) -> u32 { k: u32 = 1; c = x -> x + k; become c(n) }
