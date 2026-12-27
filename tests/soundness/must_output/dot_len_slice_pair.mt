trait Length { fn len(&self) -> usize }
instance Length for [u32] { fn len(&self) -> usize = 42 }
fn g(s: &[u32]) -> usize = s.len() * 100 + len(s)
fn main() -> usize { a: [u32; 3] = [1, 2, 3]; g(&a) }
