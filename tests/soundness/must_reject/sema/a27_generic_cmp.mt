struct P { x: u32 }
fn lt<a>(x: a, y: a) -> bool = x < y
fn main() -> bool = lt(P(x: 1), P(x: 2))
