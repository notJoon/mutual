type Bar(v: u32)
trait A<t> { fn m(x: &t) -> u32 }
trait B<t> { fn m(x: &t) -> u32 }
instance B<Bar> { fn m(x: &Bar) -> u32 = 2 }
instance A<Bar> { fn m(x: &Bar) -> u32 = 1 }
fn main() -> u32 { b = Bar(v: 0); b.m() }
