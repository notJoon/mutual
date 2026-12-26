fn rep<T: Copy>(x: T, n: u32) -> T {
    if n == 0 {
        x
    } else {
        rep(x, n - 1)
    }
}
fn run() -> u32 {
    let a = rep(42, 100);
    let b = rep(true, 3);
    if b {
        a
    } else {
        0
    }
}

fn main() {
    println!("{}", run());
}
