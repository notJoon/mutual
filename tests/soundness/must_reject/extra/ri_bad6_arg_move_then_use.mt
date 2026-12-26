fn take(b: Box<u32>) -> u32 { *b }
fn g(a: Box<u32>, n: u32) -> u32 { take(a) + n }
fn main() -> u32 { x = box(1); g(x, take(x)) }
