// A later read keeps the exclusive view live.
fn main() {
    mut x = 0u8
    r = &mut x
    *r := 1
    x := 2
    print(x)
    print(*r)
}
