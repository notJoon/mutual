// break after consuming the only element of a linear array leaves nothing behind.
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
    for t in [begin(1)] {
        rollback(t)
        break
    }
}
