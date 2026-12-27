-- pair: MO
-- expect: 42
struct S { value: u32, previous: u32 }
fn init(p: &out u32, v: u32) {
    *p := v
}
fn replace(s: &mut S, v: u32) {
    init(&out s.previous, s.value)
    init(&out s.value, v)
}
fn main() -> u32 {
    mut s = S(value: 2, previous: 0)
    replace(&mut s, 40)
    s.value + s.previous
}
