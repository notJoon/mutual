// A `_` in a match on a place behind a view leaves the value in place.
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

fn show(r: &mut (Tx, bool)) {
    match *r {
        (_, flag) -> print(flag)
    }
}

fn main() {
    mut p = (begin(1), true)
    show(&mut p)
    (t, b) = p
    rollback(t)
}
