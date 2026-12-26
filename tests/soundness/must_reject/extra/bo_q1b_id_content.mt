fn id(m: &mut &u32) -> &mut &u32 { m }
fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    if true {
        b: u32 = 2
        v = id(&mut r)
        *v := &b
    }
    *r
}
