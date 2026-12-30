// Writing before the last shared read conflicts.
fn main() {
    mut x = 3u8
    r = &x
    x := 1
    print(*r)
}
