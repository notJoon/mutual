// The checker deliberately treats moves in separate
// if statements conservatively even when their conditions
// are complementary.

fn f(k: bool) {
    x = box(k)
    if k {
        x;
    }
    if !k {
        x;
    }
}

fn main() {
    f(true)
    f(false)
}
