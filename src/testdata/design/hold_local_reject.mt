-- rejects dangling_return_view
fn hold(p: &mut &u32) -> & &u32 { &*p }
pub fn leak(x: &u32) -> & &u32 { mut v = x; hold(&mut v) }
fn main() -> u32 { x: u32 = 4; r = leak(&x); **r }
