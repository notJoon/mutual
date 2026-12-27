trait Dup<a> { fn dup<b>(x: &a, y: b) -> (b, b) }
instance Dup<u32> {
    fn dup<b: Copy>(x: &u32, y: b) -> (b, b) = (y, y)
}
fn main() -> u32 { 0 }
