struct A {}
struct B {}
impl A { fn f(&self, x: u64) -> u64 = x }
impl B { fn f(&self, x: u32) -> u32 = x }
fn main() -> u64 { a = A(); a.f(42) }
