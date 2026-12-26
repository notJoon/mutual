struct Tok {
    v: u32,
}
fn go(t: Tok, n: u32) -> u32 {
    let Tok { v } = t;
    if n == 0 {
        v
    } else {
        go(Tok { v: v + 6 }, n - 1)
    }
}
fn run() -> u32 {
    go(Tok { v: 0 }, 7)
}

fn main() {
    println!("{}", run());
}
