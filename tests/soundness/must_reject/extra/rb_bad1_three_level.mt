fn main() -> u32 {
    mut a: u32 = 1
    r = &a
    rr = &r
    rrr = &rr
    a := 2
    ***rrr
}
