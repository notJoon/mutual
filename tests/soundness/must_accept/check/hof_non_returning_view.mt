fn run<f: &u32 -> u32>(cb: f) -> u32 {
    x: u32 = 5
    cb(&x)
}
fn read(p: &u32) -> u32 = *p
fn main() -> u32 = run(read)
