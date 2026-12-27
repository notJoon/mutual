-- expect: 42
fn apply<f: u32 -> u32>(g: f, x: u32) -> u32 = g(x)
fn main() -> u32 { k: u32 = 5; apply(y -> y + k, 37) }
