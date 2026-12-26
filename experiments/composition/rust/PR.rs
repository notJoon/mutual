struct P {
    a: u32,
    b: u32,
}
fn go(p: &mut P, n: u32) {
    if n > 0 {
        let ra = &mut p.a;
        p.b += 2;
        *ra += p.b;
        go(p, n - 1)
    }
}
fn run() -> u32 {
    let mut p = P { a: 18, b: 0 };
    go(&mut p, 4);
    p.a + p.b - 4
}

fn main() {
    println!("{}", run());
}
