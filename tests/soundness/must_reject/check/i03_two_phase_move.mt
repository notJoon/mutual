struct P { a: u32 }
impl P {
    fn put(&mut self, o: P) -> u32 { self.a := 9; o.a }
}
fn main() -> u32 {
    mut p = P(a: 1)
    p.put(p)
}
