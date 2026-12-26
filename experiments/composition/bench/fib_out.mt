fn fib(n: u64, r: &out u64) {
    if n < 2 {
        *r := n
    } else {
        mut a: u64 = 0
        mut b: u64 = 0
        fib(n - 1, &out a)
        fib(n - 2, &out b)
        *r := a + b
    }
}
fn main() -> u64 {
    mut s: u64 = 0
    fib(35, &out s)
    s
}
