struct Tok {
    v: u32,
}
fn make(t: &mut Tok, v: u32) {
    *t = Tok { v }
}
fn eat(t: Tok) -> u32 {
    let Tok { v } = t;
    v
}
fn run() -> u32 {
    let mut t = Tok { v: 40 };
    let a = eat(t);
    t = Tok { v: 0 };
    make(&mut t, 2);
    a + eat(t)
}

fn main() {
    println!("{}", run());
}
