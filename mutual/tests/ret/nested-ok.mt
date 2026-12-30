// A view stored inside a borrowed tuple points past the tuple.
fn second(t: &(u8, &u8)) -> &u8 {
    (*t).1
}

fn main() {
    x = 2u8
    mut t = (1u8, &x)
    r = second(&t)
    t.0 := 9
    print(*r)
}
