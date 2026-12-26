struct P {
    a: u32,
    b: u32,
}
fn larger(p: &P) -> &u32 {
    if p.a < p.b {
        &p.b
    } else {
        &p.a
    }
}
fn run() -> u32 {
    let x = Box::new(P { a: 40, b: 3 });
    let y = Box::new(P { a: 1, b: 2 });
    let r = larger(&x);
    let s = larger(&y);
    *r + *s
}

fn main() {
    println!("{}", run());
}
