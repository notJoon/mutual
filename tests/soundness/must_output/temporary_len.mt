-- expect: 35
fn arr() -> [u32; 3] = [1, 2, 3]
fn main() -> usize = "hello".len() + arr().len() * 10
