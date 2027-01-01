// A listed polymorphic field cannot fix a type argument to its own
// quantified variable, even when the base is a temporary.
struct S<t> {
    val: [t; 0],
    g: for<a> a -> t
}

fn mk<t>() -> S<t> {
    panic()
}

fn main() {
    s = S { val: [], g: x -> x, ..mk() }
}
