view struct H { m: &mut u32 }
fn f(r: &H) -> u32 {
    p = &mut r.m
    *p := 5
    *p
}
fn main() -> u32 { mut x: u32 = 0; h = H(m: &mut x); a = &h; y = f(a); y + *a.m }
