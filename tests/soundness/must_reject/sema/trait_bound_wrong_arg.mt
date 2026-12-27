trait Convert<a, b> { fn convert(x: a) -> b }
fn bad<t: Convert<u32>>(x: t) -> bool { convert(x) }
fn main() -> u32 { 0 }
