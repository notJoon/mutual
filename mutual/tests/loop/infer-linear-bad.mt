// A loop over an unannotated parameter must still consume linear elements.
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
            print(t)
        }
    }
    f([begin(1), begin(2)])
}
