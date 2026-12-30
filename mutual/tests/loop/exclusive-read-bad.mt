// An exclusive loop borrows the whole array for the whole loop.

fn main() {
    mut a = [1u8, 2]
    for x in &mut a {
        *x := a[1]
    }
}
