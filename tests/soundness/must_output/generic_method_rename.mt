trait Pick<a> { fn pick<b>(x: &a, y: b) -> b }
instance Pick<u32> { fn pick<t>(x: &u32, y: t) -> t = y }
fn main() -> u32 { x: u32 = 1; pick(&x, 7) }
