// An exclusive view can be moved once its reborrows are no longer used.
fn main() {
    mut x = 2u8
    a = &mut x
    r = &mut *a
    *r := 9
    w = a
    *w := *w + 1
    print(x)
}
