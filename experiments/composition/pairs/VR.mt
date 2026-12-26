-- pair: VR
-- expect: 42
fn last(a: &u32, b: &u32, n: u32) -> &u32 from a, b {
    if n == 0 {
        a
    } else {
        become last(b, a, n - 1)
    }
}
fn main() -> u32 {
    x: u32 = 2
    y: u32 = 40
    p = *last(&x, &y, 3)
    q = *last(&x, &y, 4)
    p + q
}
