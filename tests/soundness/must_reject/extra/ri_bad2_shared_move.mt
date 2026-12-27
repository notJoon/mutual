struct P { b: Box<u32> }
fn take(b: Box<u32>) -> u32 { *b }
fn f(p: &P) -> u32 { take(p.b) }
fn main() -> u32 { p = P(b: box(1)); f(&p) + take(p.b) }
