trait Show<t> { fn show(x: &t) -> u32 }
fn f(x: &dyn Show) -> u32 = 1
fn main() -> u32 { y: u32 = 3; f(&y) }
