fn go(n: u32, acc: u32) -> u32 {
    if n == 0 {
        return acc;
    }
    let mut i: u32 = 0;
    let mut s = acc;
    while i < n {
        s += 1;
        i += 1;
    }
    go(n - 1, s)
}
fn run() -> u32 {
    go(8, 6)
}

fn main() {
    println!("{}", run());
}
