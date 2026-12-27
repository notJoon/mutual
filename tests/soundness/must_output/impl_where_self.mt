copy struct W<t: Copy> { x: t }
impl<t: Copy> W<t> where Self: Copy { fn get(&self) -> u32 = 42 }
fn main() -> u32 { w = W(1); w.get() }
