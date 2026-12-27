-- pair: GX
-- expect: 42
pub struct Pair<t> { pub a: t, pub b: t }
pub fn first<t>(p: &Pair<t>) -> &t from p.a {
    &p.a
}
fn main() -> u32 {
    mut p = Pair(a: 40, b: 1)
    r = first(&p)
    p.b := 2
    *r + p.b
}
