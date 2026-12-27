trait Bump { fn bump(&mut self) }
instance Bump for u32 { fn bump(&mut self) { *self := 10 } }
fn bad(rr: &mut &u32) { rr.bump() }
fn main() -> u32 { x:u32 = 4; mut r = &x; bad(&mut r); x }
