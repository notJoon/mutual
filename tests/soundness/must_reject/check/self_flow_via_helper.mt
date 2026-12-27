view struct W { r: &u32, n: u32 }
trait Tie where Self: ?Escape { fn tie(&mut self) }
fn inner(m: &mut W) { m.r := &m.n }
instance Tie for W { fn tie(&mut self) { inner(&mut self) } }
fn main() -> u32 {
    x: u32 = 1
    mut w = W(r: &x, n: 2)
    tie(&mut w)
    w.n := 5
    *w.r
}
