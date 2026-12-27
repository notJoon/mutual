trait Show { fn show(&self) -> u32 }
instance<a, b> Show for a {
    fn show(&self) -> u32 = 0
}
fn main() -> u32 { 0 }
