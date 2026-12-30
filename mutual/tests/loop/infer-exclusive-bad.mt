// A deferred loop cannot write through elements of a shared view.

fn main() {
    bump = b -> {
        for x in b {
            *x := *x + 1
        }
    }
    c = [5u8, 6]
    bump(&c)
}
