-- pair: WR
-- expect: 42
fn go(n: u32, acc: u32) -> u32 {
    if n == 0 {
        return acc
    }
    mut i: u32 = 0
    mut s = acc
    while i < n {
        s := s + 1
        i := i + 1
    }
    become go(n - 1, s)
}
fn main() -> u32 {
    go(8, 6)
}
