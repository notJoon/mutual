// A polymorphic field can be used twice
// if its type at each read is Copy.
copy enum M<a> {
    N,
    S(a)
}

struct H {
    v: forall a. M<a>
}

fn use_m(x: M<bool>) {
    print(x)
}

fn main() {
    h = H {
        v: N
    }
    use_m(h.v)
    use_m(h.v)
}
