fn bump(x:&mut u32) { *x := 10 }
fn bad(rr: &mut &u32) { rr.bump() }
fn main() -> u32 { x:u32 = 4; mut r = &x; bad(&mut r); x }
