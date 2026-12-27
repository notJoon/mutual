struct P { a: u32 }
fn rd(p: &P) -> u32 { p.a }
fn main() -> u32 {
    mut n = P(a: 1)
    f = () -> rd(&n)
    n := P(a: 5)
    n.a := 7
    f()
}
