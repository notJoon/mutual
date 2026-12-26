fn go(mut acc: Box<u32>, n: u32) -> u32 {
    if n == 0 {
        *acc
    } else {
        *acc += n;
        go(acc, n - 1)
    }
}
fn run() -> u32 {
    go(Box::new(6), 8)
}

fn main() {
    println!("{}", run());
}
