struct H {
    a: u32,
    b: u32,
    c: u32,
}
fn pick<'a>(a: &'a u32, b: &'a u32) -> &'a u32 {
    if *a > *b {
        a
    } else {
        b
    }
}
fn run() -> u32 {
    let mut x = H { a: 40, b: 0, c: 0 };
    let mut y = H { a: 0, b: 1, c: 0 };
    let r = pick(&x.a, &y.b);
    x.c = 1;
    y.a = 1;
    *r + x.c + y.a
}

fn main() {
    println!("{}", run());
}
