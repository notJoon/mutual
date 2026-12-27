struct A { x: u32 }
struct B { a: A, y: u32 }
fn init_b(o: &out B) {
    o.a.x := 40
    o.y := 2
}
fn main() -> u32 {
    mut b: B
    init_b(&out b)
    b.a.x + b.y
}
