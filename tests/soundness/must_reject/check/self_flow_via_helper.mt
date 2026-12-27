view struct W { r: &u32, n: u32 }
trait Tie<t: ?Escape> { fn tie(m: &mut t) }
fn inner(m: &mut W) { m.r := &m.n }
instance Tie<W> { fn tie(m: &mut W) { inner(&mut m) } }
fn main() -> u32 {
    x: u32 = 1
    mut w = W(r: &x, n: 2)
    tie(&mut w)
    w.n := 5
    *w.r
}
