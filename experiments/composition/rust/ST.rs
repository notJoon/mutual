struct Acc {
    total: u32,
    step: u32,
}
trait Advance {
    fn advance(&mut self);
}
impl Advance for Acc {
    fn advance(&mut self) {
        self.total += self.step
    }
}
fn run() -> u32 {
    let mut a = Acc { total: 0, step: 21 };
    a.advance();
    a.advance();
    a.total
}

fn main() {
    println!("{}", run());
}
