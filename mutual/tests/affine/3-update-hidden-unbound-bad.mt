// A listed field cannot read an earlier listed field by its label, even
// when the base is a temporary.
struct S {
    count: u8,
    other: u8
}

fn mk() -> S {
    S { count: 0, other: 0 }
}

fn main() {
    s = S { count: 1, other: count, ..mk() }
}
