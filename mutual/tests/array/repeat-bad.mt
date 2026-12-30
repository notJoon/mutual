// Repeated initialization requires a Copy element.
fn main() {
    a = [box(1u8); 2]
    print(a)
}
