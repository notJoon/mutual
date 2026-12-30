// Destructuring a Copy array copies it, so the array is still usable.

fn main() {
    a = [1u8, 2]
    [x, y] = a
    print(x + y)
    print(a)
}
