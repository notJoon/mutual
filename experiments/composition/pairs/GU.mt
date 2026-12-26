-- pair: GU
-- expect: 42
fn swap<a, b>(t: (a, b)) -> (b, a) {
    (x, y) = t
    (y, x)
}
fn main() -> u32 {
    (p, q) = swap((2, true))
    (r, s) = swap((q, 40))
    if p {
        r + s
    } else {
        0
    }
}
