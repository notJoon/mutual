trait Get { fn get(&self) -> u32 }
instance Get for u32 { fn get(&self) -> u32 = 42 }
fn main() -> u32 { b = box(42); b.get::<u32>() }
