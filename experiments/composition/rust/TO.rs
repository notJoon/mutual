struct P {
    x: u32,
}
trait Make {
    fn make(&self, dst: &mut u32);
}
impl Make for P {
    fn make(&self, dst: &mut u32) {
        *dst = self.x * 2
    }
}
fn run() -> u32 {
    let p = P { x: 21 };
    let mut r: u32 = 0;
    p.make(&mut r);
    r
}

fn main() {
    println!("{}", run());
}
