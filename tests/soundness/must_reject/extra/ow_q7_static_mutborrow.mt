type P(a: u32)
static S: P = P(a: 1)
fn set(p: &mut P) { p.a := 2 }
fn main() -> u32 { set(&mut S); S.a }
