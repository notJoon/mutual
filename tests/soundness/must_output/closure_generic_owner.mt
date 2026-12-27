-- expect: 5
fn g<t>(x: t) -> t { c = move () -> x; c() }
fn main() -> u32 = g(5)
