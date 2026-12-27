-- expect: 7
struct P { a: u32, b: u32 }
fn main() -> u32 { p = P(3, 4); f = () -> p.a + p.b; f() }
