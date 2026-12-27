trait Length { fn len(&self) -> usize }
instance Length for Box<[u32; 3]> { fn len(&self) -> usize = 42 }
fn main() -> usize { a: [u32; 3] = [1, 2, 3]; b: Box<[u32; 3]> = box(a); b.len() }
