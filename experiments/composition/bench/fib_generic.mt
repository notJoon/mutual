fn pick<t>(c: bool, a: t, b: t) -> t = if c { a } else { b }
fn fib(n: u64) -> u64 = pick(n < 2, n, if n < 2 { 0 } else { fib(n - 1) + fib(n - 2) })
fn main() -> u64 = fib(35)
