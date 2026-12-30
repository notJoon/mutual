// An exclusive view stored in a tuple cannot be moved out while a reborrow of it is live.
fn main() {
    mut x = 2u8
    mut t = (1u8, &mut x)
    r = &mut *(t.1)
    w = t.1
    *r := 9
    *w := 4
    print(x)
}
