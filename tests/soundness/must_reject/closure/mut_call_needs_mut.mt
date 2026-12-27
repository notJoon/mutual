-- rule 33: calling a `mut` closure borrows it exclusively, so its binding must be `mut`
fn bump(p: &mut u32) { c = () -> { *p += 5 }; c() }
fn main() -> u32 { mut x: u32 = 1; bump(&mut x); x }
