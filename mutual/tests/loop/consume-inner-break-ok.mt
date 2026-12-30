// A break that only leaves a loop nested inside the body is fine.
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
    for t in [begin(1), begin(2)] {
        mut i = 0u8
        while true {
            i := i + 1
            if i > 2 {
                break
            }
        }
        rollback(t)
    }
}
