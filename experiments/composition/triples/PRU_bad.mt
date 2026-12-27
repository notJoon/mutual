-- pair: PRU_bad
-- expect: reject
-- why: Two exclusive views of s.acc are live at once.
struct S { n: u32, acc: u32 }
fn add(x: &mut u32, k: u32) {
    *x := *x + k
}
fn go(st: (u32, u32)) -> u32 {
    (n, acc) = st
    mut s = S(n: n, acc: acc)
    if s.n == 0 {
        s.acc
    } else {
        ra = &mut s.acc
        add(&mut ra, s.n)
        rn = &mut s.acc
        add(&mut ra, 1)
        *rn := *rn - 1
        become go((s.n, s.acc))
    }
}
fn main() -> u32 = go((10, 0))
