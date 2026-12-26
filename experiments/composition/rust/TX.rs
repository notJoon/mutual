struct P {
    a: u32,
    b: u32,
}
trait Key {
    fn key(&self) -> &u32;
}
impl Key for u32 {
    fn key(&self) -> &u32 {
        self
    }
}
fn key_of(a: &u32) -> &u32 {
    a.key()
}
fn run() -> u32 {
    let mut p = P { a: 40, b: 0 };
    let r = key_of(&p.a);
    p.b = 2;
    *r + p.b
}

fn main() {
    println!("{}", run());
}
