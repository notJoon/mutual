// After a tuple component inside a record is moved,
// its siblings can still be read.
struct P {
    a: (Box<bool>, bool),
    b: Box<bool>
}

fn main() {
    p = P {
        a: (box(true), false),
        b: box(false)
    }
    p.a.0
    print((p.a.1, unbox(p.b)))
}
