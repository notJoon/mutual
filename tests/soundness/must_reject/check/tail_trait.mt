struct P { x: u32 }
trait Read<a> { fn read(s: &a) -> u32 }
instance Read<P> { fn read(s: &P) -> u32 = s.x }
fn main() -> u32 { p = P(42); become p.read() }
