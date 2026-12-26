struct P {
    x: u32,
    y: u32,
}
fn split(p: P) -> (u32, P) {
    let s = p.x + p.y;
    (s, P { x: p.y, y: p.x })
}
fn run() -> u32 {
    let p = P { x: 10, y: 11 };
    let (s, q) = split(p);
    let (t, r) = split(q);
    s + t + r.x - r.y + 1
}

fn main() {
    println!("{}", run());
}
