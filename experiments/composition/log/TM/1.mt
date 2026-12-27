-- pair: TM
-- expect: 42
struct C { n: u32 }
trait Bump { fn bump(&mut self, by: u32) }
instance Bump for C {
    fn bump(&mut self, by: u32) { self.n := self.n + by }
}
fn main() -> u32 {
    mut c = C(n: 30)
    c.bump(5)
    c.bump(7)
    c.n
}
