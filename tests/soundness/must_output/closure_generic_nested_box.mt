fn wrap<t, f: once t -> u32>(x: t, read: f) -> u32 {
    c1 = () -> read(x)
    c2 = () -> c1()
    c2()
}

fn main() -> u32 {
    b: Box<u32> = box(42)
    wrap(b, v -> *v)
}
