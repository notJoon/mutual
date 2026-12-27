view struct H { m: &mut u32 }
fn set(a: &mut u32) { *a := 5 }
fn f(r: &H, s: &H) -> u32 {
    v = *s.m
    set(&mut r.m)
    v + *s.m
}
fn main() -> u32 { mut x: u32 = 0; h = H(m: &mut x); f(&h, &h) }
