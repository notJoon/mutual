// `_` in an array pattern cannot drop a linear element.
linear struct Tx {
    id: u32
}

fn begin(id: u32) -> Tx {
    Tx { id: id }
}

fn rollback(t: Tx) {
    Tx { id } = t
    print(id)
}

fn main() {
    [x, _] = [begin(1), begin(2)]
    rollback(x)
}
