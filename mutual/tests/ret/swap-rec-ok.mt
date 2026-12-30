// A self-recursive call that swaps its arguments may return either one, but not a third.
fn swap(x: &u8, y: &u8, n: u8) -> &u8 {
    if n == 0 { x } else { swap(y, x, n - 1) }
}

fn main() {
    mut a = 1u8
    mut b = 2u8
    mut c = 3u8
    r = swap(&a, &b, 1)
    c := 4
    print(*r)
    print(c)
}
