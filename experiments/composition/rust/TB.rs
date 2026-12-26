struct C {
    n: u32,
}
trait Step {
    fn step(&mut self);
    fn read(&self) -> u32;
}
impl Step for C {
    fn step(&mut self) {
        self.n += 1
    }
    fn read(&self) -> u32 {
        self.n
    }
}
fn run() -> u32 {
    let mut b = Box::new(C { n: 40 });
    let c = &mut *b;
    c.step();
    c.step();
    c.read()
}

fn main() {
    println!("{}", run());
}
