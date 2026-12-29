// Every returning path consumes the transaction.
linear struct Tx { id: u32 }

fn begin() -> Tx { Tx { id: 7 } }

fn rollback(t: Tx) {
    Tx { id } = t
    print(id)
}

enum R<a> { Ok(()), Err(a) }

fn commit(t: Tx) -> R<Tx> {
    if t.id == 0 {
        rollback(t)
        Ok(())
    } else {
        Err(t)
    }
}

fn update(flag: bool) {
    t = begin()
    if flag {
        match commit(t) {
            Ok(()) -> ()
            Err(t) -> rollback(t)
        }
    } else {
        rollback(t)
    }
}

fn main() {
    update(true)
    update(false)
}
