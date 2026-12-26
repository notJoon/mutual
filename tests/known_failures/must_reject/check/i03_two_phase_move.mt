type P(a: u32)
fn put(self: &mut P, o: P) -> u32 { self.a := 9; o.a }
fn main() -> u32 {
    mut p = P(a: 1)
    p.put(p)
}
