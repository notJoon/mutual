-- pair: OWR_bad
-- expect: reject
-- why: become passes an &out view of a local of the frame that the tail call discards.
fn go(n: u32, acc: u32, res: &out u32) {
    mut a = acc
    mut k = n
    while k > 0 {
        a := a + k
        k := k - 1
        if k % 3 == 0 {
            break
        }
    }
    if k == 0 {
        *res := a
    } else {
        *res := 0
        mut t: u32 = 0
        become go(k, a, &out t)
    }
}
fn main() -> u32 {
    mut r: u32 = 0
    go(9, 0, &out r)
    r
}
