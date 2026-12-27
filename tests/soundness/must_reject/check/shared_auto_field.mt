struct S { a:u32 }
fn bad(rr: &mut &S) { rr.a := 9 }
fn main() -> u32 { s = S(a: 4); mut r = &s; bad(&mut r); s.a }
