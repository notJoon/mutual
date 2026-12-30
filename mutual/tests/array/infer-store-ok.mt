// A store through an indexed parameter is allowed once the call passes an exclusive view.

fn main() {
    set = a -> {
        a[0] := 7u8
    }
    mut arr = [1u8, 2]
    set(&mut arr)
    print(arr)
}
