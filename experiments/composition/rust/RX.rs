struct H {
    a: u32,
    b: u32,
}
fn seek(a: &u32, n: u32) -> &u32 {
    if n == 0 {
        a
    } else {
        seek(a, n - 1)
    }
}
fn run() -> u32 {
    let mut h = H { a: 40, b: 0 };
    let r = seek(&h.a, 5);
    h.b = 2;
    *r + h.b
}

fn main() {
    println!("{}", run());
}
