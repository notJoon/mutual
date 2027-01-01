// A struct cannot reuse a variant's name, and the rejected struct leaves
// nothing behind for the update below to find.
enum E { S }
struct S { a: u8 }

fn main() {
    b = S
    x = S { a: 1, ..b }
}
