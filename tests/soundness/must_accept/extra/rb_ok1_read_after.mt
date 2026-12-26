fn main() -> u32 {
    mut a: u32 = 1
    r = &a
    rr = &r
    v = **rr
    a := 2
    v + a
}
