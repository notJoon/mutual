-- pair: ET
-- expect: 42
enum Shape { Square(u32), Rect(u32, u32) }
trait Area {
    fn area(&self) -> u32
}
instance Area for Shape {
    fn area(&self) -> u32 {
        match *self {
            Square(s) -> s * s
            Rect(w, h) -> w * h
        }
    }
}
fn main() -> u32 {
    a = Square(4)
    b = Rect(2, 13)
    a.area() + b.area()
}
