struct P {
    a: u32,
    b: u32,
}
fn get_a(p: &u32) -> &u32 {
    p
}
fn bump(x: &mut u32) {
    *x += 1
}
fn run() -> u32 {
    let mut p = P { a: 20, b: 20 };
    let ra = get_a(&p.a);
    bump(&mut p.b);
    bump(&mut p.b);
    *ra + p.b
}

fn main() {
    println!("{}", run());
}
