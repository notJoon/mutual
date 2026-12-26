trait Show<t> { fn show(x: &t) -> u32 }
fn g(x: Show) -> u32 = x
fn main() -> u32 { g(true) }
