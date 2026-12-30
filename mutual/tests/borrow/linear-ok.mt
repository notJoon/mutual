// Consume the old transaction before replacing it.
linear struct Tx { id: u32 }

fn consume(t: Tx) {
    Tx { id } = t
    print(id)
}

fn set(r: &mut Tx) {
    old = *r
    consume(old)
    *r := Tx { id: 2 }
}

fn main() {
    mut t = Tx { id: 1 }
    set(&mut t)
    consume(t)
}
