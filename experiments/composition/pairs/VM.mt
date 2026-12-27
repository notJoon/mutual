-- pair: VM
-- expect: 42
struct P { a: u32, b: u32 }
fn bump_view(p: &mut P) -> &u32 from p {
    p.a := p.a + 1
    &p.a
}
fn main() -> u32 {
    mut p = P(a: 20, b: 0)
    v = bump_view(&mut p)
    x = *v
    w = bump_view(&mut p)
    x + *w - 1
}
