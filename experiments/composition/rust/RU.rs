fn go(st: (u32, u32), n: u32) -> u32 {
    let (a, b) = st;
    if n == 0 {
        a
    } else {
        go((b, a + b), n - 1)
    }
}
fn run() -> u32 {
    go((0, 1), 9) + 8
}

fn main() {
    println!("{}", run());
}
