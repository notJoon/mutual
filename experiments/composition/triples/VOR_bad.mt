-- pair: VOR_bad
-- expect: reject
-- why: become passes a view of the local parameter n, which dies with the frame.
fn larger(a: &u32, b: &u32) -> &u32 from a, b {
    if *a > *b {
        a
    } else {
        b
    }
}
fn go(n: u32, x: &u32, res: &out u32) {
    if n == 0 {
        *res := *x
    } else {
        *res := 0
        become go(n - 1, &n, &out *res)
    }
}
fn main() -> u32 {
    a: u32 = 42
    b: u32 = 7
    mut r: u32 = 0
    best = larger(&a, &b)
    go(3, best, &out r)
    r
}
