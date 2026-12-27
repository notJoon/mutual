struct P { a: u32, b: u32 }
fn main() -> u32 {
    mut bx = box(P(a: 1, b: 2))
    r = &bx.a
    (*bx).a := 9
    *r
}
