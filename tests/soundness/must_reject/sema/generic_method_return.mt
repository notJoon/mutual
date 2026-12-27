trait Read { fn read<b>(&self, y: b) -> u32 }
instance Read for u32 { fn read<b>(&self, y: b) -> bool = true }
fn main() -> u32 { x: u32 = 1; read(&x, false) }
