// Disjoint call arguments may borrow different fields.
fn f(a: &u8, b: &mut u8) {
    *b := *a
}

fn main() {
    mut x = (3u8, 0u8)
    f(&x.0, &mut x.1)
    print(x)
}
