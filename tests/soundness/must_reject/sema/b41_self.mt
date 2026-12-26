trait Show<t> { fn show(x: &t) -> u32 }
fn f(x: Self) -> bool = x
fn g(x: Show) -> bool = x
fn main() -> bool { g(3) }
