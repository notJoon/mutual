trait Show<t> { fn show(x: &t) -> u32 }
instance Show<[u32; 2]> { fn show(x: &[u32; 2]) -> u32 = 2 }
instance Show<[u32; 3]> { fn show(x: &[u32; 3]) -> u32 = 3 }
fn main() -> u32 { a: [u32; 2] = [1,2]; b: [u32; 3] = [1,2,3]; a.show() + show(b) }
