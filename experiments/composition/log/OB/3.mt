-- pair: OB
-- expect: 42
struct P { a: u32, b: u32 }
fn init(p: &out u32, v: u32) {
    *p := v
}
fn main() -> u32 {
    mut b = box(P(a: 0, b: 0))
    mut c = box(0)
    init(&out b.a, 30)
    init(&out b.b, 10)
    init(&out *c, 2)
    x = b.a
    y = b.b
    x * 100 + y + *c
}
