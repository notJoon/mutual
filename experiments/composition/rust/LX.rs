struct Tok {
    n: u32,
    m: u32,
}
fn peek(t: &Tok) -> &u32 {
    &t.n
}
fn close(t: Tok) -> u32 {
    let Tok { n: a, m: b } = t;
    a + b
}
fn run() -> u32 {
    let t = Tok { n: 20, m: 2 };
    let r = peek(&t);
    let seen = *r;
    seen + close(t)
}

fn main() {
    println!("{}", run());
}
