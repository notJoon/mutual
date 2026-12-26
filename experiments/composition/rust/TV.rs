struct P {
    x: u32,
    y: u32,
}
trait Head {
    fn head(&self) -> &u32;
}
impl Head for u32 {
    fn head(&self) -> &u32 {
        self
    }
}
fn run() -> u32 {
    let mut p = P { x: 21, y: 0 };
    let r = p.x.head();
    p.y = 0;
    *r + *r + p.y
}

fn main() {
    println!("{}", run());
}
