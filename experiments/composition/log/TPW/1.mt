-- pair: TPW
-- expect: 42
struct C { n: u32 }
struct S { c: C, step: u32 }
trait Bump { fn bump(&mut self, by: &u32) }
instance Bump for C {
    fn bump(&mut self, by: &u32) { self.n := self.n + *by }
}
fn main() -> u32 {
    mut s = S(c: C(n: 0), step: 6)
    step = &s.step
    c = &mut s.c
    mut i: u32 = 0
    while i < 7 {
        c.bump(step)
        i := i + 1
    }
    s.c.n
}
