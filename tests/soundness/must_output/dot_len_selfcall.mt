trait Length { fn len(&self) -> usize }
instance Length for [u32] { fn len(&self) -> usize = bytes_count(self) }
fn bytes_count(s: &[u32]) -> usize = s.len()
fn main() -> usize { a: [u32; 3] = [1, 2, 3]; s: &[u32] = &a; s.len() }
