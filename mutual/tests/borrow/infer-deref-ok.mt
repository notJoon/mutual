// Dereferencing an unannotated parameter is resolved by the call.

fn main() {
    show = r -> print(*r)
    set = r -> {
        *r := 1u8
    }
    mut n = 0u8
    show(&n)
    set(&mut n)
    print(n)
}
