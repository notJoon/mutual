trait Show { fn show(x: &Self) -> u32 }
instance Show for u32 { fn show(x: &Self) -> u32 = *x }
fn main() -> u32 { x: u32 = 42; show(&x) }
