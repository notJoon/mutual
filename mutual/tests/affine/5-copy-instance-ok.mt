// A value of a copy struct can be copied
// when its type argument is a copyable tuple.
copy struct P<a> {
    v: a
}

fn main() {
    x = P {
        v: (true, ())
    }
    print((x, x))
}
