type E = A | B | C
fn f(e: E) -> u32 { match e { A | B -> 1 } }
fn main() -> u32 { f(C) }
