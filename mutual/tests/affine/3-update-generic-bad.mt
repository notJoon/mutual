// `S { .., ..base }` has the type of `base`, so an update cannot change a
// type argument, not even a phantom one.
copy struct Id<b> {
    i: u8
}

fn change<a, b>(x: Id<a>) -> Id<b> {
    Id { ..x }
}

fn main() {}
