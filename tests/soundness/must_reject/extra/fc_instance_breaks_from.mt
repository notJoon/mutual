struct B { x: u32 }
trait G { fn get(&self, o: &u32) -> &u32 from self }
instance G for B { fn get(&self, o: &u32) -> &u32 = o }
fn main() -> u32 = 0
