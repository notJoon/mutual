-- pair: PO
-- expect: 42
struct P { a: u32, b: u32 }
fn init(dst: &out u32, v: u32) {
    *dst := v
}
fn main() -> u32 {
    mut p = P(a: 1, b: 2)
    ra = &mut p.a
    init(&out p.b, 20)
    *ra := *ra + 21
    p.a + p.b
}
