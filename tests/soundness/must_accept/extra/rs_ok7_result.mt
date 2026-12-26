fn f(x: u32) -> Result<u32, bool> { if x > 1 { Ok(x) } else { Err(false) } }
fn main() -> u32 { match f(2) { Ok(n) -> n; Err(_) -> 0 } }
