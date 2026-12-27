trait Read<a> { fn read<b>(x: &a, y: b) -> u32 }
instance Read<u32> { fn read<b>(x: &u32, y: b) -> bool = true }
fn main() -> u32 { x: u32 = 1; read(&x, false) }
