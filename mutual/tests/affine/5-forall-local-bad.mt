// Whether a polymorphic parameter is moved
// depends on the copyability of its declared type.
copy enum M<a> {
    N,
    S(a)
}

fn use_m(x: M<bool>) {
    print(x)
}

fn f(x: forall a. M<a>) {
    use_m(x)
    use_m(x)
}

fn main() {
    f(N)
}
