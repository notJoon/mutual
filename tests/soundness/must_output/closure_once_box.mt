-- expect: 12
fn once_it<f: once () -> u32>(g: f) -> u32 = g()
fn main() -> u32 {
    b = box(5)
    take = () -> unbox(b)
    c = box(7)
    take() + once_it(() -> unbox(c))
}
