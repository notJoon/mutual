// The checker deliberately disallows copying
// a value of a copy enum when its unresolved
// type argument lacks a Copy constraint.
copy enum Opt<a> {
    None,
    Some(a)
}

fn main() {
    x = None
    y = x
    z = x
    print(1u8)
}
