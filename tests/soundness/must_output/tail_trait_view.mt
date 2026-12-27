struct P { x: u32 }
trait Read<t> { fn read(s: &t) -> u32 }
instance Read<P> { fn read(s: &P) -> u32 = s.x }
fn forward(p: &P) -> u32 { become p.read() }
fn main() -> u32 { p = P(42); forward(&p) }
