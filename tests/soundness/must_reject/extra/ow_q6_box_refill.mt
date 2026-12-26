type P(a: u32)
fn eat(p: P) -> u32 { p.a }
fn main() -> u32 { mut b = box(P(a: 1)); p = *b; *b := P(a: 2); eat(p) + (*b).a }
