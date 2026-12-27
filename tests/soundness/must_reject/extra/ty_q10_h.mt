enum Opt<a> { No, Yes(a) }
struct X { x: Opt<X> }
fn main() -> u32 { v: X = X(x: No); 0 }
