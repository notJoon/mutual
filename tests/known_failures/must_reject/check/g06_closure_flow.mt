fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    if true {
        b: u32 = 2
        mut k = (s: &u32) -> { r := s }
        k(&b)
    }
    *r
}
