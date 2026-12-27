trait Val { fn val() -> u32 }
instance Val for u32 { fn val() -> u32 = 42 }
struct W<t> { v: t }
impl<t: Val> W<t> {
    fn answer() -> u32 = val::<t>()
    fn read(&self) -> u32 = Self.answer()
}
fn main() -> u32 { w: W<u32> = W(0); w.read() }
