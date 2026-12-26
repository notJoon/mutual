fn twice<f: once () -> u32>(g: f) -> u32 = g() + g()
fn sh<f: () -> u32>(g: f) -> u32 = g() + g()
fn mu<f: mut () -> u32>(g: f) -> u32 = g()
fn main() -> u32 {
    b: Box<u32> = box(1)
    twice(() -> { c = b; 1 })
}
