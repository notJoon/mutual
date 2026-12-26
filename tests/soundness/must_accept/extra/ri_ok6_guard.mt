type E = A(u32) | B
fn main() -> u32 { e = A(5); match e { A(n) if n > 3 -> n; A(_) -> 1; B -> 0 } }
