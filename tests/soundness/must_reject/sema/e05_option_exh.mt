fn f(o: Option<u32>) -> u32 { match o { Some(x) -> x } }
fn g(r: Result<u32, bool>) -> u32 { match r { Ok(x) -> x } }
fn main() -> u32 { 0 }
