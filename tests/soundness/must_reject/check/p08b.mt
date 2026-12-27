fn pair<a: ?Escape, b: ?Escape>(x: a, y: b) -> u32 = 0
fn main() -> u32 { mut x: u32 = 1; p = &mut x; r = &*p; pair(p, r) }
