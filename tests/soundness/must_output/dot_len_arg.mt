trait Length { fn len(&self, add: usize) -> usize }
instance Length for [u32; 3] { fn len(&self, add: usize) -> usize = add }
fn main() -> usize { a: [u32; 3] = [1, 2, 3]; a.len() * 100 + a.len(42) }
