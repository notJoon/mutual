// An element view cannot be kept past its iteration while the next element is borrowed.
fn main() {
    mut a = [1u8, 2]
    mut b = 0u8
    mut keep = &mut b
    for x in &mut a {
        print(*keep)
        keep := x
    }
}
