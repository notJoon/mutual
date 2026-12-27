struct P {}
impl P { fn put(&self, n: Box<u32>) -> u32 = 1 }
trait G { fn put<t: Copy>(&self, n: t) -> u32 }
instance G for Box<P> { fn put<t: Copy>(&self, n: t) -> u32 = 2 }
fn main() -> u32 { b = box(P()); b.put(box(42)) }
