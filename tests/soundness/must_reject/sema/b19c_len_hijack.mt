struct C { v: u32 }
trait Len<t> { fn len(c: &t) -> bool }
instance Len<C> { fn len(c: &C) -> bool = true }
fn main() -> usize { c = C(v: 1); c.len() }
