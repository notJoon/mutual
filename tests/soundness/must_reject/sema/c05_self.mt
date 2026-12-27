trait Show { fn show(&self) -> u32 }
fn g(x: Show) -> u32 = x
fn main() -> u32 { g(true) }
