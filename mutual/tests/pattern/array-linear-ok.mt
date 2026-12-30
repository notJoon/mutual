// An array pattern consumes the whole array and hands each linear element to its binding.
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
    a = [begin(1), begin(2)]
    [x, y] = a
    rollback(x)
    rollback(y)
}
