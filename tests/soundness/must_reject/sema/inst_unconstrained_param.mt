trait Show<a> { fn show(x: &a) -> u32 }
instance<a, b> Show<a> {
    fn show(x: &a) -> u32 = 0
}
fn main() -> u32 { 0 }
