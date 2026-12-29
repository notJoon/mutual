// A value of unresolved type can be used twice
// in the body when capture constrains its type to Copy.
fn main() {
    f = x -> () -> (x, x)
    print(true)
}
