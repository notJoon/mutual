struct B { x: u32 }
trait G<t> { fn get(obj: &t, o: &u32) -> &u32 from obj }
instance G<B> { fn get(obj: &B, o: &u32) -> &u32 = o }
fn main() -> u32 = 0
