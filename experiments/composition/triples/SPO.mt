-- pair: SPO
-- expect: 42
struct P { a: u32, b: u32 }
fn init(p: &out u32, from_: &u32) {
    *p := *from_ + 1
}
fn main() -> u32 {
    mut p = P(a: 0, b: 20)
    rb = &p.b
    init(&out p.a, rb)
    p.a + *rb + 1
}
