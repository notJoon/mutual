-- expect: 41
-- inner captures k, which is outer's capture
fn main() -> u32 { k: u32 = 2; outer = x -> { inner = y -> y * k; inner(x) + 1 }; outer(20) }
