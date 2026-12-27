-- pair: SR
-- expect: 42
struct Acc { sum: u32, n: u32 }
fn go(a: Acc) -> u32 {
    if a.n == 0 {
        a.sum
    } else {
        become go(Acc(sum: a.sum + a.n, n: a.n - 1))
    }
}
fn main() -> u32 {
    go(Acc(sum: 6, n: 8))
}
