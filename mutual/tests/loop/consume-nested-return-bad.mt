// Returning from the inner loop leaves linear elements in the outer iterator.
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
        for _ in [true] {
            return
        }
    }
}
