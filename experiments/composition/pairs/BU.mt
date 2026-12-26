-- pair: BU
-- expect: 42
fn make(x: u32) -> (Box<u32>, Box<u32>) {
    (box(x), box(x + 2))
}
fn main() -> u32 {
    (mut a, b) = make(20)
    *a := *a + 0
    pair = (b, a)
    (c, d) = pair
    *c + *d
}
