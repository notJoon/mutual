struct P {
    a: u32,
    b: u32,
}
fn bump(x: &mut u32, by: u32) {
    *x += by
}
fn run() -> u32 {
    let mut p = Box::new(P { a: 10, b: 20 });
    let q = &mut *p;
    let ra = &mut q.a;
    bump(&mut q.b, 5);
    bump(&mut *ra, 7);
    q.a + q.b
}

fn main() {
    println!("{}", run());
}
