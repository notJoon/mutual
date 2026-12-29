// A value of a copy struct cannot be copied
// when its type argument contains a Box.
copy struct P<a> {
    v: a
}

fn main() {
    x = P {
        v: (true, box(false))
    }
    print((x, x))
}
