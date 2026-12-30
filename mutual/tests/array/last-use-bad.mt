// All index projections overlap until the last use.
fn main() {
    mut a = [1u8, 0]
    r = &a[0]
    a[1] := 2
    print(*r)
}
