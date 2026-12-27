-- pair: TO
-- expect: 42
struct P { x: u32 }
trait Make { fn make(&self, dst: &out u32) }
instance Make for P {
    fn make(&self, dst: &out u32) {
        *dst := self.x * 2
    }
}
fn main() -> u32 {
    p = P(x: 21)
    mut r: u32 = 0
    p.make(&out r)
    r
}
