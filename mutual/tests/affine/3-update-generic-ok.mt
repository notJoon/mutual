// An update keeps the type arguments of its base, also under a type
// variable named like the struct.
copy struct Id<b> {
    i: u8
}

struct T {
    a: u8,
    b: u8
}

fn same<a>(x: Id<a>) -> Id<a> {
    Id { ..x }
}

fn g<T>(t: T) -> u8 {
    s = T { a: 1, b: 2 }
    q = T { a: 3, ..s }
    q.b
}

fn main() {
    print(same(Id { i: 4 }).i)
    print(g(true))
}
