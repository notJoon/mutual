trait Pick { fn pick<b>(&self, y: b) -> b }
instance Pick for u32 { fn pick<t>(&self, y: t) -> t = y }
fn main() -> u32 { x: u32 = 1; pick(&x, 7) }
