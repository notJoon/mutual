// Shared parents cannot grant exclusive access.
fn main() {
    mut x = 3u8
    r = &x
    s = &mut *r
    print(*s)
}
