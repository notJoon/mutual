-- same through a view: p: &Box<P> picks P.get, p: &mut Box<P> picks G.get
struct P { x: u32 }
impl P { fn get(&self) -> u32 = 1 }
trait G { fn get(&mut self) -> u32 }
instance G for Box<P> { fn get(&mut self) -> u32 = 42 }
fn f(p: &Box<P>) -> u32 = p.get()
fn g(p: &mut Box<P>) -> u32 = p.get()
fn main() -> u32 { mut b = box(P(0)); f(&b) * 100 + g(&mut b) }
