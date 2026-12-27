-- expect: 43
fn apply<f: u32 -> u32>(g: f, x: u32) -> u32 = g(x)
fn add1(x: u32) -> u32 = x + 1
fn main() -> u32 = apply(add1, 42)
