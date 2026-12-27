-- pair: TR
-- expect: 42
struct Step { by: u32 }
trait Apply { fn apply(&self, x: u32) -> u32 }
instance Apply for Step {
    fn apply(&self, x: u32) -> u32 { x + self.by }
}
fn go(s: Step, n: u32, acc: u32) -> u32 {
    if n == 0 {
        acc
    } else {
        next = s.apply(acc)
        become go(s, n - 1, next)
    }
}
fn main() -> u32 {
    go(Step(by: 6), 7, 0)
}
