struct W<t> { x: t }
impl<t> W<t> { fn f(&self) -> u32 where t: Copy = 42 }
fn main() -> u32 { w = W(1); w.f() }
