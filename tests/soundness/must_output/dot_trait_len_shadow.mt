trait Size<t> { fn len(x: &t) -> usize }
instance Size<[u32; 1]> { fn len(x: &[u32; 1]) -> usize = 42 }
fn main() -> usize { a: [u32; 1] = [7]; a.len() }
