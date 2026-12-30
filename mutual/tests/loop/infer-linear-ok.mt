// A loop over an unannotated parameter consumes linear elements passed by the call.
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
    f = a -> {
        for t in a {
            rollback(t)
        }
    }
    f([begin(1), begin(2)])
}
