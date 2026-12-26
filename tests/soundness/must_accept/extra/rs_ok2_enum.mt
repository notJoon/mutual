type E = A(u32) | B
fn main() -> u32 { e = A(4); match e { A(n) -> n; B -> 0 } }
