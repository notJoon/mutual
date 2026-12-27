-- pair: SM
-- expect: 42
struct Counter { n: u32, step: u32 }
fn tick(c: &mut Counter) {
    c.n := c.n + c.step
    c.step := c.step + 1
}
fn main() -> u32 {
    mut c = Counter(n: 27, step: 4)
    tick(&mut c)
    tick(&mut c)
    tick(&mut c)
    c.n
}
