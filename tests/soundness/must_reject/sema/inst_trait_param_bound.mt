trait Show<t: Copy> { fn show(x: &t) -> u32 }
instance Show<Box<u32>> {
    fn show(x: &Box<u32>) -> u32 = **x
}
fn main() -> u32 { 0 }
