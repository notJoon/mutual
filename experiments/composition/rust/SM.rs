struct Counter {
    n: u32,
    step: u32,
}
fn tick(c: &mut Counter) {
    c.n += c.step;
    c.step += 1;
}
fn run() -> u32 {
    let mut c = Counter { n: 27, step: 4 };
    tick(&mut c);
    tick(&mut c);
    tick(&mut c);
    c.n
}

fn main() {
    println!("{}", run());
}
