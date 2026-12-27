struct P { a: Box<u32>, b: Box<u32> }
fn take(b: Box<u32>) -> u32 { *b }
fn main() -> u32 { p = P(a: box(1), b: box(2)); take(p.a) + take(p.a) }
