// A view stored inside a borrowed tuple still protects its own target.
fn second(t: &(u8, &u8)) -> &u8 {
    (*t).1
}

fn main() {
    mut x = 2u8
    t = (1u8, &x)
    r = second(&t)
    x := 9
    print(*r)
}
