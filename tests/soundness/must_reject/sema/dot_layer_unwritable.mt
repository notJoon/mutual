-- binding mutability changes which method a dot call selects
struct P { x: u32 }
impl P { fn get(&self) -> u32 = 1 }
trait G { fn get(&mut self) -> u32 }
instance G for Box<P> { fn get(&mut self) -> u32 = 42 }
fn main() -> u32 { b = box(P(0)); b.get() }
