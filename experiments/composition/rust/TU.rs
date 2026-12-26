struct P {
    a: u32,
    b: u32,
}
trait Split {
    fn split(&self) -> (u32, u32);
}
impl Split for P {
    fn split(&self) -> (u32, u32) {
        (self.a, self.b)
    }
}
fn run() -> u32 {
    let p = P { a: 40, b: 2 };
    let (x, y) = p.split();
    x + y
}

fn main() {
    println!("{}", run());
}
