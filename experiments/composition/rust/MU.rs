fn rotate(t: &mut (u32, u32)) {
    let (a, b) = *t;
    *t = (b, a + b);
}
fn run() -> u32 {
    let mut t = (6, 12);
    rotate(&mut t);
    rotate(&mut t);
    let (x, y) = t;
    x + y - 6
}

fn main() {
    println!("{}", run());
}
