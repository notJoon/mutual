// A `_` in a match on a temporary drops its linear component.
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
    match (begin(1), true) {
        (_, flag) -> print(flag)
    }
}
