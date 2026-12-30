// Writing through an unannotated parameter needs an exclusive view.

fn main() {
    set = r -> {
        *r := 1u8
    }
    n = 0u8
    set(&n)
}
