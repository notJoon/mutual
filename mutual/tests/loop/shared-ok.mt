// A shared loop reads each element and leaves the array usable.

fn main() {
    a = [box(1u8), box(2u8)]
    for b in &a {
        print(b)
    }
    print(a)
}
