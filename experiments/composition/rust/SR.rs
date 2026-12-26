struct Acc {
    sum: u32,
    n: u32,
}
fn go(a: Acc) -> u32 {
    if a.n == 0 {
        a.sum
    } else {
        go(Acc {
            sum: a.sum + a.n,
            n: a.n - 1,
        })
    }
}
fn run() -> u32 {
    go(Acc { sum: 6, n: 8 })
}

fn main() {
    println!("{}", run());
}
