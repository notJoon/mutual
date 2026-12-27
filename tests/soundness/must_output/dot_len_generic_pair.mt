trait Length { fn len(&self) -> usize }
instance Length for [u32; 1] { fn len(&self) -> usize = 42 }
fn f<t: Length>(x: &t) -> usize = x.len()
fn main() -> usize { a: [u32; 1] = [7]; f(&a) * 100 + a.len() }
