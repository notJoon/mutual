fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    if true {
        b: u32 = 2
        t = (&mut r, 1)
        (v, n) = t
        *v := &b
    }
    *r
}
