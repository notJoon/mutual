-- expect: 14
-- y is declared inside the body; it must not become a capture
fn main() -> u32 { k: u32 = 3; f = x -> { y = x + k; y * 2 }; f(4) }
