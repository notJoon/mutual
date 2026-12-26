struct P {
    a: u32,
    b: u32,
}
fn init(p: &mut u32, v: u32) {
    *p = v
}
fn run() -> u32 {
    let mut b = Box::new(P { a: 0, b: 0 });
    let mut c = Box::new(0);
    let q = &mut *b;
    init(&mut q.a, 30);
    init(&mut q.b, 10);
    init(&mut c, 2);
    q.a + q.b + *c
}

fn main() {
    println!("{}", run());
}
