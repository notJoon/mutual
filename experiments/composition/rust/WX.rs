struct H {
    step: u32,
    total: u32,
}
fn step_of(step: &u32) -> &u32 {
    step
}
fn run() -> u32 {
    let mut h = H { step: 6, total: 0 };
    let s = step_of(&h.step);
    let mut i: u32 = 0;
    while i < 7 {
        h.total += *s;
        i += 1;
    }
    h.total
}

fn main() {
    println!("{}", run());
}
