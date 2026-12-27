struct P { a: u32 }
fn eat(p: P) -> u32 { p.a }
fn f(b: &Box<P>) -> u32 { p = **b; eat(p) }
fn main() -> u32 { b = box(P(a: 1)); n = f(&b); n + f(&b) }
