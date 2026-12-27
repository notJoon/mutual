struct P { x: u32 }
trait Read where Self: ?Escape { fn get(&self) -> u32 }
instance Read for P { fn get(&self) -> u32 = 1 }
instance Read for &P { fn get(&self) -> u32 = self.x }
fn main() -> u32 { v = P(42); p = &v; p.get() }
