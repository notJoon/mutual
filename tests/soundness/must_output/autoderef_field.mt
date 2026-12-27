-- expect: 5
struct S { a: u32 }
fn main() -> u32 { mut s: S = S(a: 5); mut r: &mut S = &mut s; mut rr: &mut &mut S = &mut r; rr.a }
