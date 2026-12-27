view struct W { r: &u32, n: u32 }
trait Tie<t> { fn tie(s: &t, m: &mut W) }
instance Tie<u32> { fn tie(s: &u32, m: &mut W) { m.r := &m.n } }
fn main() -> u32 {
    x: u32 = 1
    mut w = W(r: &x, n: 2)
    tie(&x, &mut w)
    w.n := 5
    *w.r
}
