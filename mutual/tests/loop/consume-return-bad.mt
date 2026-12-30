// return from a consuming loop over linear elements leaves the rest unconsumed.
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

fn first(a: [Tx; 2]) {
    for t in a {
        rollback(t)
        return
    }
}

fn main() {
    first([begin(1), begin(2)])
}
