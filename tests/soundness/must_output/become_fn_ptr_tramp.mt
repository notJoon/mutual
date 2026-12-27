-- expect: 12502500 (sum 1..5000)
-- tramp and loop_ tail-call each other, one of them through a fn pointer; `become` must not grow the stack
fn tramp(f: fn ((u64, u64) -> u64), n: u64, acc: u64) -> u64 { become f(n, acc) }
fn loop_(n: u64, acc: u64) -> u64 = if n == 0 { acc } else { become tramp(loop_, n - 1, acc + n) }
fn main() -> u64 = loop_(5000, 0)
