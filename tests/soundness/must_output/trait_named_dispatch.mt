trait Show<t> { fn show(obj: &t) -> u32 }
struct P { x: u32 }
instance Show<P> { fn show(obj: &P) -> u32 = obj.x + 1 }
fn twice<t: Show>(v: &t) -> u32 = show(v) + v.show()
fn main() -> u32 { p = P(x: 4); twice(&p) + show(p) }
