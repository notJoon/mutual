// Destructuring an affine array moves it.

fn main() {
    a = [box(1u8), box(2u8)]
    [x, y] = a
    print(a)
}
