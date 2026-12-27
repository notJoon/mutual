-- pair: SMB_bad
-- expect: reject
-- why: Reassigning the Box frees the allocation that the exclusive view c still points to.
struct C { n: u32, step: u32 }
fn tick(c: &mut C) {
    c.n := c.n + c.step
}
fn main() -> u32 {
    mut b = box(C(n: 0, step: 21))
    c = &mut *b
    tick(&mut *c)
    b := box(C(n: 0, step: 21))
    tick(&mut *c)
    b.n
}
