trait Length { fn len(&self) -> usize }
instance Length for [u32; 3] { fn len(&self) -> usize = 42 }
instance Length for Box<[u32; 3]> { fn len(&self) -> usize = 77 }
fn main() -> usize { a: [u32; 3] = [1, 2, 3]; b = box(a); b.len() * 100 + (*b).len() }
