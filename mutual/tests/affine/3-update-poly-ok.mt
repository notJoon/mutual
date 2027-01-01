// A listed field is checked against its polymorphic field type whether the
// base is a place or a temporary.
struct S {
    f: for<a> a -> a,
    n: u8
}

fn mk() -> S {
    S { f: x -> x, n: 1 }
}

fn main() {
    s = mk()
    u = S { f: x -> x, ..s }
    v = S { f: x -> x, ..mk() }
    print((u.f)(true))
    print((v.f)(v.n))
}
