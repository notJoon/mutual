-- expect: 9
struct S { a: u32 }
trait G<t> { fn get(obj: &t) -> u32 }
instance G<S> { fn get(obj: &S) -> u32 = obj.a }
fn make_s() -> S = S(a: 9)
fn main() -> u32 { make_s().get() }
