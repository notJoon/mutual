// Distinct binders, and an inner binder that reuses an outer name.
struct T { f: for<a, b> (a, b) -> for<a> a -> a }

fn main() {
    t = T { f: (x, y) -> z -> z }
    print((t.f)(1u8, true)(3u8))
}
