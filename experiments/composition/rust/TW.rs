struct C {
    n: u32,
}
trait Tick {
    fn tick(&mut self) -> bool;
}
impl Tick for C {
    fn tick(&mut self) -> bool {
        self.n += 1;
        self.n < 7
    }
}
fn run() -> u32 {
    let mut c = C { n: 0 };
    let mut s: u32 = 6;
    while c.tick() {
        s += 6;
    }
    s
}

fn main() {
    println!("{}", run());
}
