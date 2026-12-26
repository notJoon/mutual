fn fib(n: u64, acc: &mut u64) {
    if n < 2 {
        *acc := *acc + n
    } else {
        fib(n - 1, &mut *acc)
        fib(n - 2, &mut *acc)
    }
}
fn main() -> u64 {
    mut s: u64 = 0
    fib(35, &mut s)
    s
}
