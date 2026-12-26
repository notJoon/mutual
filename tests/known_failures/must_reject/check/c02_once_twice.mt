fn take(b: Box<u32>) -> u32 { *b }
fn main() -> u32 {
    b = box(3)
    f = () -> take(b)
    f() + f()
}
