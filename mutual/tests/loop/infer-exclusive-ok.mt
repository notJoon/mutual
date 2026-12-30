// A deferred loop can write through elements of an exclusive view.

fn main() {
    bump = b -> {
        for x in b {
            *x := *x + 1
        }
    }
    mut c = [5u8, 6]
    bump(&mut c)
    print(c)
}
