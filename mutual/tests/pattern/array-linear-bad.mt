// Every linear element bound by an array pattern must still be consumed.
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
    [x, y] = [begin(1), begin(2)]
    rollback(x)
}
