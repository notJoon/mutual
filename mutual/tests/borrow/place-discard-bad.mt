// After a `_` match the linear value is still there, so overwriting it drops it.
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

fn replace(r: &mut (Tx, bool)) {
    match *r {
        (_, flag) -> print(flag)
    }
    *r := (begin(2), false)
}

fn main() {
    mut p = (begin(1), true)
    replace(&mut p)
    (t, b) = p
    rollback(t)
}
