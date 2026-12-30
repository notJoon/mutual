// The array loan lasts past the element view's last use in the body.
fn main() {
    mut a = [1u8, 2]
    for x in &mut a {
        *x := 0
        print(a[1])
    }
}
