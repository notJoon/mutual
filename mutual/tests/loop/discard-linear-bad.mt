// `for _ in` cannot drop linear elements.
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
    for _ in [begin(1), begin(2)] {
        print(0u8)
    }
}
