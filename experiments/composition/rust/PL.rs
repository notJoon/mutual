struct P {
    a: u32,
    b: u32,
}
fn bump(x: &mut u32) {
    *x += 1
}
fn close(p: P) -> u32 {
    let P { a, b } = p;
    a + b
}
fn run() -> u32 {
    let mut p = P { a: 20, b: 20 };
    let ra = &mut p.a;
    bump(&mut p.b);
    bump(ra);
    close(p)
}

fn main() {
    println!("{}", run());
}
