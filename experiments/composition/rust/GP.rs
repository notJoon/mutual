struct P {
    a: u32,
    b: u32,
}
fn swap<T: Copy>(x: &mut T, y: &mut T) {
    let tx = *x;
    *x = *y;
    *y = tx;
}
fn run() -> u32 {
    let mut p = P { a: 2, b: 4 };
    swap(&mut p.a, &mut p.b);
    p.a * 10 + p.b
}

fn main() {
    println!("{}", run());
}
