struct P {
    x: u32,
    y: u32,
}
enum Shape {
    Pt(P),
    Empty,
}
fn sum(s: Shape) -> u32 {
    match s {
        Shape::Pt(P { x: a, y: b }) => a + b,
        Shape::Empty => 0,
    }
}
fn run() -> u32 {
    let s = Shape::Pt(P { x: 40, y: 2 });
    sum(s) + sum(Shape::Empty)
}

fn main() {
    println!("{}", run());
}
