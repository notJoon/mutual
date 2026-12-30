// The view outlives the inner owner.
fn main() {
    r = {
        x = 1u8
        &x
    }
    print(*r)
}
