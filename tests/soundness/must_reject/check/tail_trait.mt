struct P { x: u32 }
trait Read { fn read(&self) -> u32 }
instance Read for P { fn read(&self) -> u32 = self.x }
fn main() -> u32 { p = P(42); become p.read() }
