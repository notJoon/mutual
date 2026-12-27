struct A {}
struct B {}
impl A {
    fn len(&self) -> usize = 100
    fn read(&self) -> usize = 20
}
impl B { fn read(&self) -> usize = 19 }
fn read() -> usize = 1
fn main() -> usize {
    a: [u32; 2] = [0, 0]
    a.len() + A().read() + B().read() + read()
}
