// Returning an exclusive view next to its own reborrow would alias them.
fn f(a: &mut u8) -> (&mut u8, &mut u8) {
    r = &mut *a
    (r, a)
}
fn main() {
    mut x = 1u8
    t = f(&mut x)
    print(*(t.0))
}
