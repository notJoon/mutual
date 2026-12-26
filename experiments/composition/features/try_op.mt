fn f(r: Result<u32, bool>) -> Result<u32, bool> { v = r?; Ok(v + 1) }
fn main() -> u32 = match f(Ok(41)) { Ok(v) -> v; Err(_) -> 0 }
