trait Put<b> { fn put(&self, y: &b) -> u32 }
fn bad<a: Put>(x: &a) -> u32 = 0
fn main() -> u32 { 0 }
