-- expect: 9
struct S { a: u32 }
trait G { fn get(&self) -> u32 }
instance G for S { fn get(&self) -> u32 = self.a }
fn make_s() -> S = S(a: 9)
fn main() -> u32 { make_s().get() }
