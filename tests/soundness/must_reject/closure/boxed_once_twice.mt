fn main() -> u32 {
    x = box(5)
    b = box(() -> unbox(x))
    c = () -> b()
    c() + c()
}
