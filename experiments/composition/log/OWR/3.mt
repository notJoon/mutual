-- pair: OWR
-- expect: 45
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
        become go(k, a, &out *res)
    }
}
fn main() -> u32 {
    mut r: u32 = 0
    go(9, 0, &out r)
    r
}
