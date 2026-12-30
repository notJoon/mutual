// A consuming loop hands each linear element to the body exactly once.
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
    for t in [begin(1), begin(2)] {
        rollback(t)
    }
}
