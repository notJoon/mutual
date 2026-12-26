fn go(n: u32, acc: u32) -> u32 { if n == 0 { acc } else { become go(n - 1, acc + 6) } }
fn main() -> u32 = go(7, 0)
