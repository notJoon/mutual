// A `_` in a match on an owned place does not consume the linear value.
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
    p = (begin(1), true)
    match p {
        (_, flag) -> print(flag)
    }
    (t, b) = p
    rollback(t)
}
