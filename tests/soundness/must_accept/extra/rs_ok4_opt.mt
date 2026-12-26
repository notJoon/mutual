fn f(o: Option<u32>) -> u32 { match o { Some(n) -> n; None -> 0 } }
fn main() -> u32 { f(Some(3)) + f(None) }
