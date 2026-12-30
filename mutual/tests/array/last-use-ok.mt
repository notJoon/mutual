// The element loan ends after the print.
fn main() {
    mut a = [1u8, 0]
    r = &a[0]
    print(*r)
    a[1] := 2
}
