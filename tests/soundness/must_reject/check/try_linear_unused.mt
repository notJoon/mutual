linear struct Token { n: u32 }
fn f(o: Option<Token>) -> Option<u32> { o?; Some(0) }
fn main() -> u32 = 0
