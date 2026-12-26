struct P {
    a: u32,
    b: u32,
}
fn run() -> u32 {
    let mut p = P { a: 0, b: 0 };
    let ra = &mut p.a;
    while p.b < 7 {
        *ra += 5;
        p.b += 1;
    }
    p.a + p.b
}

fn main() {
    println!("{}", run());
}
