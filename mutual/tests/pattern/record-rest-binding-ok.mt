// A binding pattern can end with `..` too. Destructuring binds the whole
// value, so the unlisted `Copy` field of `p` is dropped with it.
struct P { a: u8, b: bool }

fn main() {
    p = P { a: 1, b: true }
    P { a, .. } = p
    P { .. } = P { a: 2, b: false }
    print(a)
}
