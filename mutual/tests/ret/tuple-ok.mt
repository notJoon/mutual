// Each result component borrows only its own origin until its last use.
fn both(x: &u8, y: &mut u8) -> (&u8, &mut u8) {
    (x, y)
}

fn main() {
    mut a = 1u8
    mut b = 2u8
    t = both(&a, &mut b)
    print(*(t.0))
    a := 5
    *(t.1) := 6
    print(a)
    print(b)
}
