// A consuming loop over a Copy array copies it, and the array is evaluated once.

fn main() {
    mut a = [1u8, 2]
    for x in a {
        a := [9u8, 9]
        print(x)
    }
    print(a)
}
