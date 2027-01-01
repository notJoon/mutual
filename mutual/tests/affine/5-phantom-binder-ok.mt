// The `a` of the field is bound by its own `for<a>`, so the parameter `a`
// holds no value and `F<Box<u8>>` is Copy.
copy struct F<a> {
    f: for<a> a -> a
}

fn main() {
    x: F<Box<u8>> = F { f: y -> y }
    z = x
    w = x
    print((z.f)(1u8) + (w.f)(2u8))
}
