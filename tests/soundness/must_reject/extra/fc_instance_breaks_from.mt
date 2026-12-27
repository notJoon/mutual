type B(x: u32)
trait G<t> { fn get(self: &t, o: &u32) -> &u32 from self }
instance G<B> { fn get(self: &B, o: &u32) -> &u32 = o }
fn main() -> u32 = 0
