trait Show { fn show(&self) -> u32 }
impl<a, b> Show for a {
    fn show(&self) -> u32 = 0
}
fn main() -> u32 { 0 }
