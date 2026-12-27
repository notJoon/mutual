struct P { x: u32 }
impl P {
    fn read(&self) -> u32 = self.x
}
fn put(s: &mut P, x: u32) { s.x := x }
fn init(s: &out P) { *s := P(42) }
fn main() -> u32 { p = P(42); become p.read() }
