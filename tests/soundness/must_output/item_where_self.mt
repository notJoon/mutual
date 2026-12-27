copy struct W<t: Copy> { x: t }
impl<t: Copy> W<t> { fn get(&self) -> u32 where Self: Copy = 42 }
fn main() -> u32 { w = W(1); w.get() }
