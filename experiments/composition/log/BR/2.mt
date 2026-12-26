-- pair: BR
-- expect: 42
fn go(mut acc: Box<u32>, n: u32) -> u32 {
    if n == 0 {
        *acc
    } else {
        *acc := *acc + n
        become go(acc, n - 1)
    }
}
fn main() -> u32 {
    go(box(6), 8)
}
