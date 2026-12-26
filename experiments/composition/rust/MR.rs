fn go(acc: &mut u32, n: u32) {
    if n > 0 {
        *acc += 6;
        go(&mut *acc, n - 1)
    }
}
fn run() -> u32 {
    let mut s: u32 = 0;
    go(&mut s, 7);
    s
}

fn main() {
    println!("{}", run());
}
