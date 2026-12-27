-- argument type decides layer: Box-layer candidate skipped because its argument type differs
struct P { x: u32 }
impl P { fn put(&self, v: u32) -> u32 = v }
trait G { fn put(&self, v: bool) -> u32 }
instance G for Box<P> { fn put(&self, v: bool) -> u32 = 0 }
fn main() -> u32 { b = box(P(0)); n: u32 = 42; b.put(n) }
