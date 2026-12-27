trait Size { fn len(&self) -> usize }
instance Size for [u32; 1] { fn len(&self) -> usize = 42 }
fn main() -> usize { a: [u32; 1] = [7]; a.len() }
