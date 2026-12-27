view type H(m: &mut u32)
fn two(a: &mut u32, b: &mut u32) -> u32 { *a := 1; *b := 2; *a }
fn f(r: &H, s: &H) -> u32 = two(&mut r.m, &mut s.m)
fn main() -> u32 { mut x: u32 = 0; h = H(m: &mut x); f(&h, &h) }
