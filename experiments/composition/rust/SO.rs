struct P {
    x: u32,
    y: u32,
}
fn init(p: &mut P, k: u32) {
    *p = P { x: k, y: k + 2 }
}
fn run() -> u32 {
    let mut p = P { x: 0, y: 0 };
    init(&mut p, 20);
    p.x + p.y
}

fn main() {
    println!("{}", run());
}
