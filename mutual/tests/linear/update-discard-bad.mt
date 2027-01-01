// `..mk()` drops the fields the literal lists, so a linear one is lost.
linear struct Tx {
    id: u32
}

linear struct Pair {
    tx: Tx,
    n: u32
}

fn mk() -> Pair {
    Pair { tx: Tx { id: 1 }, n: 2 }
}

fn main() {
    Pair { tx: Tx { id }, n } = Pair { tx: Tx { id: 3 }, ..mk() }
    print(id)
    print(n)
}
