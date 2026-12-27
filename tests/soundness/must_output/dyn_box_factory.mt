-- expect: 31 (10 + 21 + 0)
-- boxed closures that own a Box, returned as `Box<dyn>` and dropped through the vtable (check with `leaks`)
fn make(n: u32) -> Box<dyn ((u32 -> u32) + Escape)> {
    b = box(n)
    box(move (x: u32) -> x + *b)
}
fn main() -> u32 {
    f = make(10)
    g = make(20)
    h: Box<dyn ((u32 -> u32) + Escape)> = box((x: u32) -> x)
    f(0) + g(1) + h(0)
}
