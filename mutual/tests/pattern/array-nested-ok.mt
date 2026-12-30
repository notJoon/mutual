// Array patterns nest with tuple patterns.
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
    [(t, n), (u, m)] = [(begin(1), 1u8), (begin(2), 2u8)]
    print(n + m)
    rollback(t)
    rollback(u)
}
