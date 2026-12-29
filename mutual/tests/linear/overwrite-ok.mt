// A moved slot may be refilled.
linear struct Tx { id: u32 }

fn begin() -> Tx { Tx { id: 7 } }

fn rollback(t: Tx) {
    Tx { id } = t
    print(id)
}

fn main() {
    mut t = begin()
    rollback(t)
    t := begin()
    rollback(t)
}
