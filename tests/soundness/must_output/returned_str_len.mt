-- expect: 5
fn s() -> &str = "hello"
fn main() -> usize = s().len()
