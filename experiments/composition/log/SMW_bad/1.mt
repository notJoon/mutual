-- pair: SMW_bad
-- expect: reject
-- why: A field view taken before the loop is written while the whole struct is exclusively borrowed inside the loop.
struct C { n: u32, sum: u32 }
fn tick(c: &mut C) {
    c.n := c.n + 1
    c.sum := c.sum + 6
}
fn main() -> u32 {
    mut c = C(n: 0, sum: 0)
    w = &mut c.sum
    loop {
        v = &mut c
        tick(&mut *v)
        *w := 0
        if v.n == 7 {
            break
        }
    }
    c.sum
}
