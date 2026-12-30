// Each iteration releases its view before the next write.
fn main() {
    mut x = 0u8
    while x < 2 {
        x := x + 1
        r = &x
        print(*r)
    }
}
