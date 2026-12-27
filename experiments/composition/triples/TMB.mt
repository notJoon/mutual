-- pair: TMB
-- expect: 42
struct C { n: u32 }
trait Bump { fn bump(&mut self, by: u32) }
instance Bump for C {
    fn bump(&mut self, by: u32) { self.n := self.n + by }
}
fn drive(c: &mut C) {
    c.bump(20)
    c.bump(22)
}
fn main() -> u32 {
    mut b = box(C(n: 0))
    drive(&mut *b)
    b.n
}
