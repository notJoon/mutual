-- pair: TX
-- expect: 42
pub struct P { pub a: u32, pub b: u32 }
pub trait Key<t> { fn key(v: &t) -> &u32 from v }
instance Key<P> { fn key(v: &P) -> &u32 from v.a { &v.a } }
pub fn key_of(p: &P) -> &u32 from p.a = p.key()
fn main() -> u32 {
    mut p = P(a: 40, b: 0)
    r = key_of(&p)
    p.b := 2
    *r + p.b
}
