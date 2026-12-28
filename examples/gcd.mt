fn gcd(x, y: i32) -> i32 {
    mut a = x
    mut b = y
    while b != 0 {
        r = a % b
        a := b
        b := r
    }
    a
}

fn main() -> i32 {
    gcd(48, 18)
}
