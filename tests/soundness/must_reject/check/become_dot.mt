struct P { x: u32 }
fn read(s: &P) -> u32 = s.x
fn put(s: &mut P, x: u32) { s.x := x }
fn init(s: &out P) { *s := P(42) }
fn main() -> u32 { p = P(42); become p.read() }
