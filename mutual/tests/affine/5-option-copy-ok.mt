// The built-in `Option<a>` is `Copy` when `a` is.
fn main() {
    o = Some(1u8)
    p = o
    print(o)
    print(p)
}
