struct Tok {
    n: u32,
}
fn step(t: Tok) -> Tok {
    let Tok { n: v } = t;
    Tok { n: v + 6 }
}
fn finish(t: Tok) -> u32 {
    let Tok { n: v } = t;
    v
}
fn run() -> u32 {
    let mut t = Tok { n: 0 };
    let mut i: u32 = 0;
    while i < 7 {
        t = step(t);
        i += 1;
    }
    finish(t)
}

fn main() {
    println!("{}", run());
}
