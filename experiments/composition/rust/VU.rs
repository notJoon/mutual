struct P {
    a: u32,
    b: u32,
}
fn both(p: &P) -> (&u32, &u32) {
    (&p.b, &p.a)
}
fn run() -> u32 {
    let p = P { a: 2, b: 40 };
    let (x, y) = both(&p);
    *x + *y
}

fn main() {
    println!("{}", run());
}
