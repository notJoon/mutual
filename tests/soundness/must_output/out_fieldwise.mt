struct P { a: u32, b: u32 }
fn init(o: &out P) {
    o.a := 40
    o.b := 2
}
fn main() -> u32 {
    mut p = P(a: 0, b: 0)
    init(&out p)
    p.a + p.b
}
