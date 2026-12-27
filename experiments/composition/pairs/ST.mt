-- pair: ST
-- expect: 42
struct Acc { total: u32, step: u32 }
trait Advance<t> {
    fn advance(x: &mut t)
}
instance Advance<Acc> {
    fn advance(x: &mut Acc) {
        x.total := x.total + x.step
    }
}
fn main() -> u32 {
    mut a = Acc(total: 0, step: 21)
    a.advance()
    a.advance()
    a.total
}
