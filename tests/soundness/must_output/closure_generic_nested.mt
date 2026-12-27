-- expect: 42 (7 * 6)
-- a closure built inside a generic function, capturing that function's generic value, passed to another generic
fn apply<g: u32 -> u32>(k: g, v: u32) -> u32 = k(v)
fn scale<t: Copy>(x: t, n: u32, pick: fn (t -> u32)) -> u32 = apply((v: u32) -> v * pick(x), n)
fn id32(x: u32) -> u32 = x
fn main() -> u32 = scale(6, 7, id32)
