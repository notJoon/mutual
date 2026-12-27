trait Get { fn get(self) -> u32 }
instance Get for u32 { fn get(self) -> u32 = self }
fn main() -> u32 { x: u32 = 42; b = box(x); b.get() }
