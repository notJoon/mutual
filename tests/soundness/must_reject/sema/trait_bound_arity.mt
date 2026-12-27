trait Put<a, b> { fn put(x: &a, y: &b) -> u32 }
fn bad<a: Put>(x: &a) -> u32 = 0
fn main() -> u32 { 0 }
