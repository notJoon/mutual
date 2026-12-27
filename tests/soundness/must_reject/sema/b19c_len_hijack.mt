struct C { v: u32 }
trait Len { fn len(&self) -> bool }
instance Len for C { fn len(&self) -> bool = true }
fn main() -> usize { c = C(v: 1); c.len() }
