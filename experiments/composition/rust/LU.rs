struct Tok {
    v: u32,
}
fn split(t: Tok) -> (Tok, Tok) {
    let Tok { v } = t;
    (Tok { v: v / 2 }, Tok { v: v - v / 2 })
}
fn eat(t: Tok) -> u32 {
    let Tok { v } = t;
    v
}
fn run() -> u32 {
    let (a, b) = split(Tok { v: 42 });
    eat(a) + eat(b)
}

fn main() {
    println!("{}", run());
}
