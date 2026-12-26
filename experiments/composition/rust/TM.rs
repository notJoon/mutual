struct C {
    n: u32,
}
trait Bump {
    fn bump(&mut self, by: u32);
}
impl Bump for C {
    fn bump(&mut self, by: u32) {
        self.n += by
    }
}
fn run() -> u32 {
    let mut c = C { n: 30 };
    c.bump(5);
    c.bump(7);
    c.n
}

fn main() {
    println!("{}", run());
}
