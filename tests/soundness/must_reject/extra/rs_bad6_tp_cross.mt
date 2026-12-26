type W<a>(v: a)
fn get<b, c>(w: W<c>) -> b { w.v }
fn main() -> u32 { get::<u32, bool>(W(v: true)) }
