type P(x: u32)
fn f(x: P.Item) -> u32 = x.x
fn main() -> u32 = f(P(x: 9))
