static B: Box<u32> = box(1)
fn take(b: Box<u32>) -> u32 { *b }
fn main() -> u32 { take(B) + take(B) }
