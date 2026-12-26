-- pair: RU
-- expect: 42
fn go(st: (u32, u32), n: u32) -> u32 {
    (a, b) = st
    if n == 0 {
        a
    } else {
        become go((b, a + b), n - 1)
    }
}
fn main() -> u32 {
    go((0, 1), 9) + 8
}
