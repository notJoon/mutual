-- pair: ST
-- expect: 42
struct Acc { total: u32, step: u32 }
trait Advance {
    fn advance(&mut self)
}
instance Advance for Acc {
    fn advance(&mut self) {
        self.total := self.total + self.step
    }
}
fn main() -> u32 {
    mut a = Acc(total: 0, step: 21)
    a.advance()
    a.advance()
    a.total
}
