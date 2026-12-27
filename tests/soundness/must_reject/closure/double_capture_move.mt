fn take(b: Box<u32>) -> u32 = unbox(b)
fn main() -> u32 {
    b = box(5)
    c = () -> take(b) + take(b)
    c()
}
