// A linear type in a phantom argument puts no linear value in the field.
linear struct Tx {
    i: u8
}

copy struct Id<a> {
    i: u8
}

copy struct Row {
    i: Id<Tx>
}

fn main() {
    r = Row { i: Id { i: 3 } }
    s = r
    print(r.i.i + s.i.i)
}
