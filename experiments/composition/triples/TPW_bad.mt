-- pair: TPW_bad
-- expect: reject
-- why: The trait method receives an exclusive view of s.c and a shared view of its own field s.c.n across loop iterations.
struct C { n: u32 }
struct S { c: C, step: u32 }
trait Bump<t> { fn bump(x: &mut t, by: &u32) }
instance Bump<C> {
    fn bump(x: &mut C, by: &u32) { x.n := x.n + *by }
}
fn main() -> u32 {
    mut s = S(c: C(n: 0), step: 6)
    step = &s.c.n
    c = &mut s.c
    mut i: u32 = 0
    while i < 7 {
        c.bump(step)
        i := i + 1
    }
    s.c.n
}
