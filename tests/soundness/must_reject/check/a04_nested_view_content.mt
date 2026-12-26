fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    m = &mut r
    if true {
        b: u32 = 2
        *m := &b
    }
    **m
}
