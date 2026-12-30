// The call keeps both argument loans alive.
fn f(a: &u8, b: &mut u8) {
    *b := *a
}

fn main() {
    mut x = 1u8
    f(&x, &mut x)
}
