fn id<a>(x: a) -> a = x
fn pick<a, b>(x: a, y: b) -> b = y
fn main() -> u64 {
    a: u64 = id(40)
    b = pick(true, 2)
    a + pick((), b)
}
