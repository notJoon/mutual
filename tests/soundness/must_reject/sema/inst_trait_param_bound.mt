trait Show where Self: Copy { fn show(&self) -> u32 }
instance Show for Box<u32> {
    fn show(&self) -> u32 = **self
}
fn main() -> u32 { 0 }
