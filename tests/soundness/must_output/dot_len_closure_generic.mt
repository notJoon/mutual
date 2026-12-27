trait Length { fn len(&self) -> usize }
instance Length for [u32; 3] { fn len(&self) -> usize = 42 }
fn apply<f: &[u32; 3] -> usize>(g: f, x: &[u32; 3]) -> usize = g(x)
fn main() -> usize { a: [u32; 3] = [1, 2, 3]; apply(x -> x.len(), &a) }
