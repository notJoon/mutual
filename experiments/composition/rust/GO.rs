struct P {
    a: u32,
    b: u32,
}
fn put<T>(dst: &mut T, v: T) {
    *dst = v
}
fn run() -> u32 {
    let mut n: u32 = 0;
    let mut p = P { a: 0, b: 0 };
    put(&mut n, 2);
    put(&mut p, P { a: 30, b: 10 });
    n + p.a + p.b
}

fn main() {
    println!("{}", run());
}
