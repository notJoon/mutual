struct P { x: u32 }
trait Get<t> { fn get(x: &t) -> u32 }
instance Get<P> { fn get(x: &P) -> u32 { x.x } }
fn twice<a: Get>(v: &a) -> u32 = v.get() + v.get()
fn main() -> u32 { p = P(x: 21); twice(&p) }
