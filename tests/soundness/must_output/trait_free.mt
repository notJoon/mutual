trait Free { fn free(&self) -> u32 }
impl Free for u32 { fn free(&self) -> u32 = 3 }
fn main() -> u32 { x: u32 = 1; free(&x) }
