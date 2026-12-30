// An exclusive view cannot be moved while a reborrow of it is live.
fn main() {
    mut x = 2u8
    a = &mut x
    r = &mut *a
    w = a
    *r := 9
    *w := 4
    print(x)
}
