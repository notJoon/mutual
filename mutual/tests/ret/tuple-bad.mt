// The exclusive component still protects its origin while it is live.
fn both(x: &u8, y: &mut u8) -> (&u8, &mut u8) {
    (x, y)
}

fn main() {
    mut a = 1u8
    mut b = 2u8
    t = both(&a, &mut b)
    b := 5
    *(t.1) := 6
}
