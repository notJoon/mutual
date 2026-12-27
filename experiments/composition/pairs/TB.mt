-- pair: TB
-- expect: 42
struct C { n: u32 }
trait Step {
    fn step(&mut self)
    fn read(&self) -> u32
}
instance Step for C {
    fn step(&mut self) {
        self.n := self.n + 1
    }
    fn read(&self) -> u32 {
        self.n
    }
}
fn main() -> u32 {
    mut b = box(C(n: 40))
    c = &mut *b
    c.step()
    c.step()
    c.read()
}
