fn f(mut o: &out u32, q: &out u32) {
    o := q
    *o := 7
    *q := 5
}
fn main() -> u32 {
    mut x: u32
    mut y: u32
    f(&out x, &out y)
    x + y
}
