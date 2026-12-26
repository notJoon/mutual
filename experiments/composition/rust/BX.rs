struct H {
    a: Box<u32>,
    n: u32,
}
fn inner(a: &u32) -> &u32 {
    a
}
fn run() -> u32 {
    let mut h = H {
        a: Box::new(40),
        n: 0,
    };
    let r = inner(&h.a);
    h.n = 2;
    *r + h.n
}

fn main() {
    println!("{}", run());
}
