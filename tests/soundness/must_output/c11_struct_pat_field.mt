struct In { a: u32, b: u32 }
struct Out { z: u32, inner: In }
fn main() -> u32 {
    o = Out(z: 100, inner: In(a: 1, b: 2))
    In(a: v, b: w) = o.inner
    v + w
}
