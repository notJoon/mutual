trait Read<a, b> { fn get(x: &a, y: b) -> u32 }
instance Read<Box<u32>, bool> { fn get(x: &Box<u32>, y: bool) -> u32 = 7 }
instance Read<u32, u32> { fn get(x: &u32, y: u32) -> u32 = *x }
fn main() -> u32 { b = box(42); n: u32 = 1; get(&*b, n) }
