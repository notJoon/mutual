// A view used after the loop remains live on its back edge.
fn main() {
    mut x = 0u8
    r = &x
    while x < 2 {
        x := x + 1
    }
    print(*r)
}
