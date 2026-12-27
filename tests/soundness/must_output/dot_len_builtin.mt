trait Length { fn len(&self) -> usize }
instance Length for [u32; 1] { fn len(&self) -> usize = 42 }
fn main() -> usize { a: [u32; 1] = [7]; a.len() }
