pinned type Pin(x: u32)
fn swap<a>(x: &mut a, y: &mut a) {
    t = *x
    *x := *y
    *y := t
}
fn bad(p: &mut Pin, q: &mut Pin) {
    swap(&mut p, &mut q)
}
fn mv(p: &mut Pin, q: &mut Pin) {
    t = *p
    *p := *q
    *q := t
}
fn byval(p: Pin) -> Pin = p
fn main() -> u32 { 0 }
