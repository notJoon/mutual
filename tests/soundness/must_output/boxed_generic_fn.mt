struct P { x: u32 }
trait Read<t> { fn get(s: &t) -> u32 }
instance<t> Read<Box<t>> { fn get(s: &Box<t>) -> u32 = 42 }
fn main() -> u32 { p = box(P(42)); get(&p) }
