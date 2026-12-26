fn main() -> u32 {
    mut a: u32 = 1
    r = &a
    rr = &r
    a := 2
    **rr
}
