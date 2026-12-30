// Indexing and len on a lambda parameter are resolved by the call, whichever argument comes first.

fn apply<a>(g: a -> (), x: a) {
    g(x)
}

fn apply2<a>(x: a, g: a -> ()) {
    g(x)
}

fn main() {
    apply(v -> print(v[0]), [1u8, 2])
    apply2([3u8, 4], v -> print(v[1]))
    n = a -> print(len(a))
    n([5u8, 6, 7])
    arr = [8u8, 9]
    r = a -> print(a[1])
    r(&arr)
    print(arr)
}
