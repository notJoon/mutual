fn even(n: u32) -> bool {
    if n == 0 { return true }
    odd(n - 1)
}

fn odd(n: u32) -> bool {
    if n == 0 { return false }
    even(n - 1)
}

fn main() -> bool {
    even(20)
}
