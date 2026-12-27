view struct W { r: &u32, n: u32 }
trait Tie { fn tie(&self, m: &mut W) }
instance Tie for u32 { fn tie(&self, m: &mut W) { m.r := &m.n } }
fn main() -> u32 {
    x: u32 = 1
    mut w = W(r: &x, n: 2)
    tie(&x, &mut w)
    w.n := 5
    *w.r
}
