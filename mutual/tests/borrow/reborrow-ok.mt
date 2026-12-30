// The parent resumes after its child dies.
fn main() {
    mut x = 0u8
    r = &mut x
    s = &*r
    print(*s)
    *r := 1
    print(x)
}
