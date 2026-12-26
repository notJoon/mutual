struct H {
    a: u32,
    b: u32,
}
fn a_mut(a: &mut u32) -> &mut u32 {
    a
}
fn run() -> u32 {
    let mut h = H { a: 1, b: 2 };
    let r = a_mut(&mut h.a);
    *r += 39;
    *r + h.b
}

fn main() {
    println!("{}", run());
}
