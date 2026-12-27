struct P { x: u32 }
trait Get { fn get(&self) -> u32 }
instance Get for P { fn get(&self) -> u32 { self.x } }
fn twice<a: Get>(v: &a) -> u32 = v.get() + v.get()
fn main() -> u32 { p = P(x: 21); twice(&p) }
