// Two exclusive views overlap.
fn main() {
    mut x = 0u8
    r = &mut x
    s = &mut x
    *r := 1
    *s := 2
    print(x)
}
