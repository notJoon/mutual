// Exclusive views are used in sequence.
fn main() {
    mut x = 0u8
    r = &mut x
    *r := 1
    s = &mut x
    *s := 2
    print(x)
}
