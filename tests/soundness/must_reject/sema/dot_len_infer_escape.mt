trait Length where Self: ?Escape { fn len(&self) -> usize }
impl Length for &[u32; 3] { fn len(&self) -> usize = 42 }
fn main() -> usize { a: [u32; 3] = [1, 2, 3]; f = x -> x.len(); f(&a) }
