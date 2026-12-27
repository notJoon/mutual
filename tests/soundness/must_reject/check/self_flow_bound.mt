view struct W { r: &u32, n: u32 }
trait Tie<t: ?Escape> { fn tie(m: &mut t) }
instance Tie<W> { fn tie(m: &mut W) { m.r := &m.n } }
fn delegate<a: Tie + ?Escape>(s: &mut a) { s.tie() }
fn main() -> u32 {
    x: u32 = 1
    mut w = W(r: &x, n: 2)
    delegate(&mut w)
    w.n := 5
    *w.r
}
