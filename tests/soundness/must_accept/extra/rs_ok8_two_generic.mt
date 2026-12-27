struct Pair<a, b> { x: a, y: b }
fn snd<a, b>(p: Pair<a, b>) -> b { p.y }
fn main() -> u32 { snd(Pair(x: true, y: 9)) }
