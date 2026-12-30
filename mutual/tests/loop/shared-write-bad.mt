// The array cannot be written while a shared loop borrows it.

fn main() {
    mut a = [1u8, 2]
    for x in &a {
        a[0] := 9
        print(x)
    }
}
