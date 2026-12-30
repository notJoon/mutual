// A consuming loop moves an affine array.

fn main() {
    a = [box(1u8), box(2u8)]
    for b in a {
        print(unbox(b))
    }
    print(a)
}
