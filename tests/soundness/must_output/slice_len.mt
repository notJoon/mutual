fn total(xs: &[u32]) -> u32 {
    mut s: u32 = 0
    mut i: usize = 0
    while i < xs.len() { s := s + xs[i]; i := i + 1 }
    s
}
fn main() -> u32 { a: [u32; 3] = [1, 2, 3]; total(&a) }
