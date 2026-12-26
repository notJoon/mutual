struct Counter {
    n: u32,
}
struct Both {
    a: Counter,
    b: Counter,
}
trait Tick {
    fn tick(&mut self);
}
impl Tick for Counter {
    fn tick(&mut self) {
        self.n += 1
    }
}
fn run() -> u32 {
    let mut s = Both {
        a: Counter { n: 10 },
        b: Counter { n: 29 },
    };
    let ra = &mut s.a;
    s.b.tick();
    ra.tick();
    ra.tick();
    s.a.n + s.b.n
}

fn main() {
    println!("{}", run());
}
