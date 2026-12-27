-- pair: ET
-- expect: 42
enum Shape { Square(u32), Rect(u32, u32) }
trait Area<t> {
    fn area(x: &t) -> u32
}
instance Area<Shape> {
    fn area(x: &Shape) -> u32 {
        match *x {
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
