fn init(p: &mut (u32, u32), x: u32) {
    *p = (x, x + 2)
}
fn run() -> u32 {
    let mut t = (0, 0);
    init(&mut t, 20);
    let (a, b) = t;
    a + b
}

fn main() {
    println!("{}", run());
}
