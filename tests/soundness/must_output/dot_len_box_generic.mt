trait Length { fn len(&self) -> usize }
instance Length for Box<[u32; 3]> { fn len(&self) -> usize = 77 }
fn generic<t>(b: &Box<[t; 3]>) -> usize = b.len()
fn concrete(b: &Box<[u32; 3]>) -> usize = b.len()
fn main() -> usize {
    a: [u32; 3] = [1, 2, 3]
    b = box(a)
    generic(&b) * 100 + concrete(&b)
}
