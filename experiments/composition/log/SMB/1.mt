-- pair: SMB
-- expect: 42
struct C { n: u32, step: u32 }
fn tick(c: &mut C) {
    c.n := c.n + c.step
}
fn main() -> u32 {
    mut b = box(C(n: 0, step: 21))
    tick(&mut *b)
    tick(&mut *b)
    b.n
}
