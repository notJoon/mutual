trait Read<b> { fn get(&self, y: b) -> u32 }
instance Read<bool> for Box<u32> { fn get(&self, y: bool) -> u32 = 7 }
instance Read<u32> for u32 { fn get(&self, y: u32) -> u32 = *self }
fn main() -> u32 { b = box(42); n: u32 = 1; get(&*b, n) }
