struct S { a: u32 }
fn two(x: &mut u32, y: &mut u32) { *x := 1; *y := 2 }
fn main() -> u32 { mut s: S = S(a: 0); mut r: &mut S = &mut s; mut rr: &mut &mut S = &mut r; two(&mut rr.a, &mut (**rr).a); s.a }
