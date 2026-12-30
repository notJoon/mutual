// An exclusive loop writes each element through its view.

fn main() {
    mut a = [1u8, 2]
    for x in &mut a {
        *x := *x + 10
    }
    print(a)
}
