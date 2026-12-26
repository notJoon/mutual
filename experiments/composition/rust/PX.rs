struct P {
    a: u32,
    b: u32,
}
fn a_mut(a: &mut u32) -> &mut u32 {
    a
}
fn run() -> u32 {
    let mut p = P { a: 20, b: 20 };
    let ra = a_mut(&mut p.a);
    let rb = &mut p.b;
    *rb += 1;
    *ra += 1;
    p.a + p.b
}

fn main() {
    println!("{}", run());
}
