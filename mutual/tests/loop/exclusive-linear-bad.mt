// Overwriting a linear element through the loop view drops it.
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
    mut a = [begin(1), begin(2)]
    for t in &mut a {
        *t := begin(3)
    }
    [x, y] = a
    rollback(x)
    rollback(y)
}
