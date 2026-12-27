copy struct Big { a: u64, b: u64, c: u64, d: u64 }
fn f(n: u64, acc: Big) -> u64 { if n == 0 { acc.a + acc.d } else { become g(n - 1, acc.a + 1) } }
fn g(n: u64, x: u64) -> u64 { become f(n, Big(a: x, b: 0, c: 0, d: n)) }
fn main() -> u64 = f(1000, Big(a: 0, b: 0, c: 0, d: 0))
