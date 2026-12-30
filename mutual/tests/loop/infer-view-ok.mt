// A loop over an unannotated parameter iterates a view when the call passes one.

fn main() {
    arr = [1u8, 2]
    f = a -> {
        for e in a {
            print(e)
        }
    }
    f(&arr)
    print(arr)
}
