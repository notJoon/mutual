trait T { fn main(&self) -> u32 }
instance T for u8 { fn main(&self) -> u32 = 99 }
fn main() -> u32 = 1
