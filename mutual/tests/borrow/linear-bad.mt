// An initialized linear referent cannot be overwritten.
linear struct Tx { id: u32 }

fn consume(t: Tx) {
    Tx { id } = t
    print(id)
}

fn set(r: &mut Tx) {
    *r := Tx { id: 2 }
}
