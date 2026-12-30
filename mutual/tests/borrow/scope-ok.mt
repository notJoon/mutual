// The view dies before the inner owner.
fn main() {
    {
        x = 1u8
        r = &x
        print(*r)
    }
}
