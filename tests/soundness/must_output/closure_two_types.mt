-- expect: 22
-- one `apply` instance per closure type
fn apply<f: u32 -> u32>(g: f, x: u32) -> u32 = g(x)
fn main() -> u32 { a = apply(x -> x + 1, 1); k: u32 = 10; b = apply(x -> x * k, 2); a + b }
