trait Show { fn show(&self) -> u32 }
struct P { x: u32 }
instance Show for P { fn show(&self) -> u32 = self.x + 1 }
fn twice<t: Show>(v: &t) -> u32 = show(v) + v.show()
fn main() -> u32 { p = P(x: 4); twice(&p) + show(p) }
