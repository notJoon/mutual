fn idr(a: &u32) -> &u32 = a
fn f(k: fn (&u32 -> &u32), a: &u32) -> &u32 { become k(a) }
fn main() -> u32 {
    mut x: u32 = 1
    r = f(idr, &x)
    v = *r
    x := 2
    v + x
}
