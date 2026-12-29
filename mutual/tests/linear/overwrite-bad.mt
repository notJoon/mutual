// A store cannot discard the old transaction.
linear struct Tx { id: u32 }

fn begin() -> Tx { Tx { id: 7 } }

fn rollback(t: Tx) {
    Tx { id } = t
    print(id)
}

fn main() {
    mut t = begin()
    t := begin()
    rollback(t)
}
