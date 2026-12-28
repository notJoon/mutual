trait Read<b> { fn get(&self, y: b) -> u32 }
impl Read<bool> for Box<u32> { fn get(&self, y: bool) -> u32 = 7 }
impl Read<u32> for u32 { fn get(&self, y: u32) -> u32 = *self }
fn main() -> u32 { b = box(42); n: u32 = 1; get(&*b, n) }
