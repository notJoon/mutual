struct Tok {
    v: u32,
}
fn bump(t: &mut Tok) {
    t.v += 1
}
fn eat(t: Tok) -> u32 {
    let Tok { v } = t;
    v
}
fn run() -> u32 {
    let mut t = Tok { v: 40 };
    bump(&mut t);
    bump(&mut t);
    eat(t)
}

fn main() {
    println!("{}", run());
}
