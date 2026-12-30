// Even len reads the array, which the exclusive loop borrows.
fn main() {
    mut a = [1u8, 2]
    for x in &mut a {
        if len(a) > 0usize {
            *x := 0
        }
    }
}
