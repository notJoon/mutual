// continue before consuming the linear element drops it.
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
        if t.id == 1 {
            continue
        }
        rollback(t)
    }
}
