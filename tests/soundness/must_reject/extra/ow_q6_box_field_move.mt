type P(a: Box<u32>, b: Box<u32>)
fn take(b: Box<u32>) -> u32 { *b }
fn main() -> u32 { bx = box(P(a: box(1), b: box(2))); n = take(bx.a); m = take((*bx).a); n + m }
