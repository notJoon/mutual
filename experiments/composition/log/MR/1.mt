-- pair: MR
-- expect: 42
fn go(acc: &mut u32, n: u32) {
    if n > 0 {
        *acc := *acc + 6
        become go(&mut *acc, n - 1)
    }
}
fn main() -> u32 {
    mut s: u32 = 0
    go(&mut s, 7)
    s
}
