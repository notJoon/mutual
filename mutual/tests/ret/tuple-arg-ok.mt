// A tuple of views passed by value keeps each component's origin apart.
fn first(p: (&u8, &u8)) -> &u8 {
    p.0
}

fn main() {
    mut a = 1u8
    mut b = 2u8
    t = first((&a, &b))
    b := 3
    print(*t)
}
