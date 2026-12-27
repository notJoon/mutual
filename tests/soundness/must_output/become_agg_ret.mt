copy struct Pair { a: u64, b: u64 }
fn f(n: u64, a: u64) -> Pair { if n == 0 { Pair(a: a, b: 7) } else { become g(n - 1, a + 1, 0) } }
fn g(n: u64, a: u64, z: u64) -> Pair { become f(n, a) }
fn main() -> u64 { p = f(1000, 0); p.a + p.b }
