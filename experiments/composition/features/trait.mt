struct P { x: u32 }
trait Get<t> { fn get(x: &t) -> u32 }
instance Get<P> { fn get(x: &P) -> u32 { x.x } }
fn main() -> u32 { p = P(x: 42); p.get() }
