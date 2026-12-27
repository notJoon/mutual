enum E { A(bool), B }
fn main() -> u32 { e = A(true); match e { A(true) -> 1; A(false) -> 2; B -> 0 } }
