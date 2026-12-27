struct P { a: u32, b: u32 }
fn bump(p: &mut u32) { *p := *p + 1 }
fn main() -> u32 { mut p = P(a: 20, b: 20); ra = &mut p.a; bump(&mut p.b); *ra := *ra + 1; p.a + p.b }
