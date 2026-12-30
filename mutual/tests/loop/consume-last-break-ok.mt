// A conditional break after consuming the only element is allowed.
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
    done = true
    for t in [begin(1)] {
        rollback(t)
        if done {
            break
        }
    }
}
