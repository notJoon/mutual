struct P { a: u32, b: u32 }
fn take(p: P) -> u32 = p.a + p.b
fn init(o: &out P) {
    o.a := 40
    o.b := 2
}
fn main() -> u32 {
    mut p = P(a: 1, b: 2)
    x = take(p)
    init(&out p)
    x + p.a + p.b
}
