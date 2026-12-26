fn take(b: Box<u32>) -> u32 { *b }
fn f(p: &mut Box<u32>) -> u32 { b = *p; take(b) }
fn main() -> u32 { mut x = box(1); f(&mut x) + take(x) }
