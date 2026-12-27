struct P { x: u32 }
trait Read { fn read(&self) -> u32 }
instance Read for P { fn read(&self) -> u32 = self.x }
fn forward(p: &P) -> u32 { become p.read() }
fn main() -> u32 { p = P(42); forward(&p) }
