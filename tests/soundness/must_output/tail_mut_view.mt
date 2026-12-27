struct P { x: u32 }
impl P {
    fn add(&mut self, x: u32) -> u32 { self.x := self.x + x; self.x }
}
fn forward(p: &mut P) -> u32 { become p.add(p.x) }
fn main() -> u32 { mut p = P(21); forward(&mut p) }
