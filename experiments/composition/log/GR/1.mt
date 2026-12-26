-- pair: GR
-- expect: 42
fn rep<t: Copy>(x: t, n: u32) -> t {
    if n == 0 {
        x
    } else {
        become rep(x, n - 1)
    }
}
fn main() -> u32 {
    a = rep(42, 100)
    b = rep(true, 3)
    if b {
        a
    } else {
        0
    }
}
