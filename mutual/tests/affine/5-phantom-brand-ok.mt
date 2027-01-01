// A handle whose only type argument is a rigid brand is Copy,
// so it can be used twice.
copy struct Id<b> {
    i: u8
}

fn twice<b>(h: Id<b>) -> u8 {
    x = h
    y = h
    x.i + y.i
}

fn main() {
    print(twice(Id { i: 2 }))
}
