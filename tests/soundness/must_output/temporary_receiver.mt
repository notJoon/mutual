-- expect: 9
type S(a: u32)
trait G { fn get(self: &Self) -> u32 }
instance G<S> { fn get(self: &S) -> u32 = self.a }
fn make_s() -> S = S(a: 9)
fn main() -> u32 { make_s().get() }
