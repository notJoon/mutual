struct H {
    a: u32,
    b: u32,
    n: u32,
}
fn both<'a, 'b>(a: &'a u32, b: &'b u32) -> (&'a u32, &'b u32) {
    (a, b)
}
fn run() -> u32 {
    let mut h = H { a: 30, b: 10, n: 0 };
    let (x, y) = both(&h.a, &h.b);
    h.n = 2;
    *x + *y + h.n
}

fn main() {
    println!("{}", run());
}
