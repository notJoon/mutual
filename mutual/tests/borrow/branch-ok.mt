// Both possible owners are free after the last use.
fn f(k: bool) {
    mut a = 1u8
    mut b = 2u8
    r = if k {
        &mut a
    } else {
        &mut b
    }
    print(*r)
    print(a)
}

fn main() {
    f(false)
}
