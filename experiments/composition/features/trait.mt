struct P { x: u32 }
trait Get { fn get(&self) -> u32 }
impl Get for P { fn get(&self) -> u32 { self.x } }
fn main() -> u32 { p = P(x: 42); p.get() }
