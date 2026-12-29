// A value moved on a path that reaches
// continue is still moved on the next iteration.
fn main() {
    mut i = 0u8
    x = box(i)
    while i < 2 {
        print(unbox(x))
        i := i + 1
        continue
    }
}
