// A linear type in a stored argument makes the field linear, so the
// struct must be declared `linear`.
linear struct Tx {
    i: u8
}

struct Keep<a> {
    v: a
}

struct Row {
    k: Keep<Tx>
}

fn main() {}
