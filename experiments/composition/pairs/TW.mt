-- pair: TW
-- expect: 42
struct C { n: u32 }
trait Tick { fn tick(&mut self) -> bool }
instance Tick for C {
    fn tick(&mut self) -> bool {
        self.n := self.n + 1
        self.n < 7
    }
}
fn main() -> u32 {
    mut c = C(n: 0)
    mut s: u32 = 6
    while c.tick() {
        s := s + 6
    }
    s
}
