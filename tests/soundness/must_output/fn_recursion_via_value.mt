-- expect: 385
fn rec(f: fn (u32 -> u32), n: u32) -> u32 = if n == 0 { 0 } else { f(n) + rec(f, n - 1) }
fn sq(x: u32) -> u32 = x * x
fn main() -> u32 = rec(sq, 10)
