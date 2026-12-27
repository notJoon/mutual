struct W<t> { x: t }
trait V { fn v(&self) -> u32 }
instance V for W<u32> { fn v(&self) -> u32 = 42 }
impl<t> W<t> where Self: V { fn get(&self) -> u32 = self.v() }
fn main() -> u32 { w: W<u32> = W(1); w.get() }
