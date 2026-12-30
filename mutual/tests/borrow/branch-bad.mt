// Either owner may be exclusively borrowed.
fn f(k: bool) {
    mut a = 1u8
    mut b = 2u8
    r = if k {
        &mut a
    } else {
        &mut b
    }
    print(a)
    print(*r)
}

fn main() {
    f(false)
}
