fn main() -> u32 {
    a: [u32; 4] = [1, 2, 3, 4]
    mut s: u32 = 0
    mut i: usize = 0
    while i < 4 { s := s + a[i]; i := i + 1 }
    s
}
