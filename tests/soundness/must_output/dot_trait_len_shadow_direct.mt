trait Size { fn len(&self) -> usize }
impl Size for [u32; 1] { fn len(&self) -> usize = 42 }
fn main() -> usize { a: [u32; 1] = [7]; len(&a) }
