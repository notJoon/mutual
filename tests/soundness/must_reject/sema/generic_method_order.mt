trait Pick { fn pick<b, c>(&self, y: b, z: c) -> b }
instance Pick for u32 { fn pick<t, u>(&self, y: u, z: t) -> t = z }
fn main() -> u32 = 0
