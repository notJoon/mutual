trait A<b> { fn a(&self, b: b) -> u32 }
trait C<b> where Self: A<b> { fn c(&self, b: b) -> u32 }
instance A<bool> for u32 { fn a(&self, b: bool) -> u32 = *self }
instance C<bool> for u32 { fn c(&self, b: bool) -> u32 = *self }
fn read<t: C<bool>>(x: &t) -> u32 = x.c(true)
fn main() -> u32 { n: u32 = 42; read(&n) }
