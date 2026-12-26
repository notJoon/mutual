enum Shape {
    Square(u32),
    Rect(u32, u32),
}
trait Area {
    fn area(&self) -> u32;
}
impl Area for Shape {
    fn area(&self) -> u32 {
        match *self {
            Shape::Square(s) => s * s,
            Shape::Rect(w, h) => w * h,
        }
    }
}
fn run() -> u32 {
    let a = Shape::Square(4);
    let b = Shape::Rect(2, 13);
    a.area() + b.area()
}

fn main() {
    println!("{}", run());
}
