struct P {
    a: u32,
    b: u32,
}
fn init(dst: &mut u32, v: u32) {
    *dst = v
}
fn run() -> u32 {
    let mut p = P { a: 1, b: 2 };
    let ra = &mut p.a;
    init(&mut p.b, 20);
    *ra += 21;
    p.a + p.b
}

fn main() {
    println!("{}", run());
}
