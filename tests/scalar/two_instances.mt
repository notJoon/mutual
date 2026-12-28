-- Two instances of one trait method must get distinct native symbols.
trait Size { fn size(&self) -> u32 }
impl Size for u32 { fn size(&self) -> u32 = 4 }
impl Size for bool { fn size(&self) -> u32 = 1 }
fn main() -> u32 = 7
