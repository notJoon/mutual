// Destructuring a linear record moves its affine field into the binding.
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

linear struct Transfer {
    buf: Box<u8>,
    tx: Tx
}

fn main() {
    Transfer { buf, tx } = Transfer { buf: box(7u8), tx: begin(1) }
    print(unbox(buf))
    rollback(tx)
}
