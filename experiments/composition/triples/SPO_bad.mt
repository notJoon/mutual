-- pair: SPO_bad
-- expect: reject
-- why: The shared view passed as input aliases the &out place, so the callee reads a slot it has not filled.
struct P { a: u32, b: u32 }
fn init(p: &out u32, from_: &u32) {
    *p := *from_ + 1
}
fn main() -> u32 {
    mut p = P(a: 0, b: 20)
    rb = &p.a
    init(&out p.a, rb)
    p.a + *rb + 1
}
