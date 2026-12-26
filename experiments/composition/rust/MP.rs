struct P {
    a: u32,
    b: u32,
}
fn transfer(from_: &mut u32, to: &mut u32, n: u32) {
    *from_ -= n;
    *to += n * 2;
}
fn run() -> u32 {
    let mut p = P { a: 10, b: 22 };
    transfer(&mut p.a, &mut p.b, 10);
    p.a + p.b
}

fn main() {
    println!("{}", run());
}
