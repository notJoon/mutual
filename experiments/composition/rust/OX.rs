struct H {
    a: u32,
    b: u32,
}
fn split<'a>(a: &'a u32, b: &u32, dst: &mut u32) -> &'a u32 {
    *dst = *b;
    a
}
fn run() -> u32 {
    let mut h = H { a: 40, b: 2 };
    let mut n: u32 = 0;
    let r = split(&h.a, &h.b, &mut n);
    h.b = 0;
    *r + n + h.b
}

fn main() {
    println!("{}", run());
}
