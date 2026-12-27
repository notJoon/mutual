-- pair: TU
-- expect: 42
struct P { a: u32, b: u32 }
trait Split {
    fn split(&self) -> (u32, u32)
}
instance Split for P {
    fn split(&self) -> (u32, u32) {
        (self.a, self.b)
    }
}
fn main() -> u32 {
    p = P(a: 40, b: 2)
    (x, y) = p.split()
    x + y
}
