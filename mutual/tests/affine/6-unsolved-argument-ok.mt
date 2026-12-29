// A value of a copy enum can be copied
// when a capture adds a Copy constraint
// to its unresolved type argument.
copy enum Opt<a> {
    None,
    Some(a)
}

fn main() {
    x = None
    f = () -> (x, x)
    print(f())
}
