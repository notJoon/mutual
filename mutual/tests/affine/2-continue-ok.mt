// Restoring a value before continue
// makes it available on the next iteration.
fn main() {
    mut i = 0u8
    mut x = box(i)
    while i < 2 {
        print(unbox(x))
        i := i + 1
        x := box(i)
        continue
    }
    print(unbox(x))
}
