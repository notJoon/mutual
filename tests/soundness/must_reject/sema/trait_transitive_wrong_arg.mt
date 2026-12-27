trait A<b> { fn a(&self, b: b) -> u32 }
trait C<b> where Self: A<b> {}
fn read<t: C<bool>>(x: &t, n: u32) -> u32 = x.a(n)
