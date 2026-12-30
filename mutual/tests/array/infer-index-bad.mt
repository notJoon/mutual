// Indexing a lambda parameter later bound to a non-array is rejected.

fn apply<a>(g: a -> (), x: a) {
    g(x)
}

fn main() {
    apply(v -> print(v[0]), 3u8)
}
