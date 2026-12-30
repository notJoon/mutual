// return after consuming the only element of a linear array leaves nothing behind.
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

fn first(a: [Tx; 1]) {
    for t in a {
        rollback(t)
        return
    }
}

fn main() {
    first([begin(7)])
}
