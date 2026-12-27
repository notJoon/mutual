struct P { x: u32 }
trait Read<t: ?Escape> { fn get(s: &t) -> u32 }
instance Read<P> { fn get(s: &P) -> u32 = 1 }
instance Read<&P> { fn get(s: & &P) -> u32 = s.x }
fn main() -> u32 { v = P(42); p = &v; p.get() }
