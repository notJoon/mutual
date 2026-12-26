struct P {
    a: u32,
    b: u32,
}
fn run() -> u32 {
    let mut p = P { a: 1, b: 2 };
    let (x, y) = (&mut p.a, &mut p.b);
    *x += 9;
    *y += 30;
    *x += 0;
    p.a + p.b
}

fn main() {
    println!("{}", run());
}
