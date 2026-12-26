struct Tok {
    v: u32,
}
fn peek(t: &Tok) -> &u32 {
    &t.v
}
fn eat(t: Tok) -> u32 {
    let Tok { v } = t;
    v
}
fn run() -> u32 {
    let t = Tok { v: 21 };
    let r = peek(&t);
    let x = *r;
    x + eat(t)
}

fn main() {
    println!("{}", run());
}
