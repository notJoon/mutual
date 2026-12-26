fn take(b: Box<u32>) -> u32 { *b }
fn f(p: &mut Box<u32>) -> u32 { b = *p; n = take(b); *p := box(n + 1); n }
fn main() -> u32 { mut x = box(1); f(&mut x) + take(x) }
