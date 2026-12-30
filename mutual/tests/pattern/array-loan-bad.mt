// An array cannot be destructured while one of its elements is borrowed.

fn main() {
    a = [box(1u8), box(2u8)]
    r = &a[0]
    [x, y] = a
    print(r)
}
