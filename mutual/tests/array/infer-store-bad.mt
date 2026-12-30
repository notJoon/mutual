// A store through an indexed parameter needs an exclusive view.

fn main() {
    set = a -> {
        a[0] := 7u8
    }
    arr = [1u8, 2]
    set(&arr)
}
