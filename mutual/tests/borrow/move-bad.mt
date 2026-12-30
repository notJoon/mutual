// A live view prevents moving the owner.
fn main() {
    p = box(1u8)
    r = &p
    q = p
    print(*r)
}
