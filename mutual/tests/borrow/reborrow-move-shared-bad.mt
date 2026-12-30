// A shared reborrow of an exclusive view also keeps the view from moving.
fn main() {
    mut x = 2u8
    a = &mut x
    s = &*a
    w = a
    *w := 4
    print(*s)
}
