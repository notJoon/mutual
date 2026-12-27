-- pair: TR
-- expect: 42
struct Step { by: u32 }
trait Apply<t> { fn apply(s: &t, x: u32) -> u32 }
instance Apply<Step> {
    fn apply(s: &Step, x: u32) -> u32 { x + s.by }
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
