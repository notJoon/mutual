-- pair: SMW
-- expect: 42
struct C { n: u32, sum: u32 }
fn tick(c: &mut C) {
    c.n := c.n + 1
    c.sum := c.sum + 6
}
fn main() -> u32 {
    mut c = C(n: 0, sum: 0)
    loop {
        v = &mut c
        tick(&mut *v)
        if v.n == 7 {
            break
        }
    }
    c.sum
}
