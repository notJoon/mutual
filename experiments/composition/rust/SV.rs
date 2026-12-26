struct P {
    x: u32,
    y: u32,
}
fn bigger(p: &P) -> &u32 {
    if p.x > p.y {
        &p.x
    } else {
        &p.y
    }
}
fn run() -> u32 {
    let p = P { x: 2, y: 42 };
    let r = bigger(&p);
    *r
}

fn main() {
    println!("{}", run());
}
