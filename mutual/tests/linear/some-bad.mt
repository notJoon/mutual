// A catch-all arm cannot discard a linear enum.
linear struct Tx { id: u32 }

fn begin() -> Tx { Tx { id: 7 } }

fn rollback(t: Tx) {
    Tx { id } = t
    print(id)
}

enum Maybe<a> { Some(a), None }

fn main() {
    x = Some(begin())
    match x {
        Some(t) if t.id == 0 -> rollback(t)
        _ -> ()
    }
}
