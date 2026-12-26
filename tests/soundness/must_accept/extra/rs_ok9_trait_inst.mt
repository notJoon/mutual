type P(x: u32)
trait Show<t> { fn show(x: &t) -> u32 }
instance Show<P> { fn show(x: &P) -> u32 { x.x } }
fn main() -> u32 { p = P(x: 5); p.show() }
