-- pair: TX
-- expect: 42
pub struct P { pub a: u32, pub b: u32 }
pub trait Key { fn key(&self) -> &u32 from self }
instance Key for P { fn key(&self) -> &u32 from self.a { &self.a } }
pub fn key_of(p: &P) -> &u32 from p.a = p.key()
fn main() -> u32 {
    mut p = P(a: 40, b: 0)
    r = key_of(&p)
    p.b := 2
    *r + p.b
}
