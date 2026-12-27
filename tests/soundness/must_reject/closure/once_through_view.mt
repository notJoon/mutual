-- a `once` function value is consumed by its call, so it cannot be called through a view
fn call(f: &dyn (once () -> u32)) -> u32 = f()
fn main() -> u32 { 0 }
