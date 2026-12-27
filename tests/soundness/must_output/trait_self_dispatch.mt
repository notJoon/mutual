trait Show { fn show(self: &Self) -> u32 }
type P(x: u32)
instance Show<P> { fn show(self: &P) -> u32 = self.x + 1 }
fn twice<t: Show>(v: &t) -> u32 = v.show() + v.show()
fn main() -> u32 { p = P(x: 4); twice(&p) }
