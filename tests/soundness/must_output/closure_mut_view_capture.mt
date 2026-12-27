-- expect: 6 (1 + 5)
-- writing through a captured `&mut` makes the closure `mut`, so calling it needs a `mut` binding (rule 33)
fn bump(p: &mut u32) { mut c = () -> { *p += 5 }; c() }
fn main() -> u32 { mut x: u32 = 1; bump(&mut x); x }
