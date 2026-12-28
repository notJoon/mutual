trait Dup { fn dup<b>(&self, y: b) -> (b, b) }
impl Dup for u32 {
    fn dup<b: Copy>(&self, y: b) -> (b, b) = (y, y)
}
fn main() -> u32 { 0 }
