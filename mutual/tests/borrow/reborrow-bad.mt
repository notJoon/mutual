// The child still uses its share of the parent.
fn main() {
    mut x = 0u8
    r = &mut x
    s = &*r
    *r := 1
    print(*s)
}
