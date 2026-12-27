trait Pick<a> { fn pick<b, c>(x: &a, y: b, z: c) -> b }
instance Pick<u32> { fn pick<t, u>(x: &u32, y: u, z: t) -> t = z }
fn main() -> u32 = 0
