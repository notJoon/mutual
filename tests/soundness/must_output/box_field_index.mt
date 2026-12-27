-- `b.b` through Box auto-deref must name field `b`, not field 0.
struct P { a: u32, b: u32 }
fn main() -> u32 {
    mut b = box(P(a: 1, b: 40))
    b.b := b.b + 1
    b.a + b.b
}
