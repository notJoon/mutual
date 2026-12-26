type P(a: u32)
fn eat(p: P) -> u32 { p.a }
fn main() -> u32 { b = box(P(a: 1)); p = *b; q = *b; eat(p) + eat(q) }
