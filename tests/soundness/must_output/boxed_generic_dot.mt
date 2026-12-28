struct P { x: u32 }
trait Read { fn get(&self) -> u32 }
impl<t> Read for Box<t> { fn get(&self) -> u32 = 42 }
fn main() -> u32 { p = box(P(42)); p.get() }
