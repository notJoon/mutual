// A guard may compare the subject with itself.
fn main() {
    n = 1u8
    match n {
        x if x == n -> print(x)
        _ -> ()
    }
}
