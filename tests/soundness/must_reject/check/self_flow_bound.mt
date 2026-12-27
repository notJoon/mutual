view struct W { r: &u32, n: u32 }
trait Tie where Self: ?Escape { fn tie(&mut self) }
instance Tie for W { fn tie(&mut self) { self.r := &self.n } }
fn delegate<a: Tie + ?Escape>(s: &mut a) { s.tie() }
fn main() -> u32 {
    x: u32 = 1
    mut w = W(r: &x, n: 2)
    delegate(&mut w)
    w.n := 5
    *w.r
}
