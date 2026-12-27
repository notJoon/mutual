struct P { a: u32 }
static S: P = P(a: 1)
fn eat(p: P) -> u32 { p.a }
fn main() -> u32 { eat(S) + eat(S) }
