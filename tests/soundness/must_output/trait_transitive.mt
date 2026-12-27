trait A<b> where Self: Copy { fn a(&self, b: b) -> u32 }
trait B<b> where Self: A<b> { fn b(&self) -> u32 }
trait C<b> where Self: B<b> { fn c(&self) -> u32 }
instance A<bool> for u32 { fn a(&self, b: bool) -> u32 = *self }
instance B<bool> for u32 { fn b(&self) -> u32 = 0 }
instance C<bool> for u32 { fn c(&self) -> u32 = 0 }
fn read<t: C<bool>>(x: &t) -> u32 { y = *x; y.a(true) }
fn main() -> u32 { n: u32 = 42; read(&n) }
