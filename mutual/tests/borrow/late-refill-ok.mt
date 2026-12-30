// An argument may refill a hole behind the view before the call borrows through it.
fn put(r: &mut u8, n: u8) { *r := n }

fn f(r: &mut (Box<u8>, u8)) {
    b = (*r).0
    put(&mut (*r).1, {
        (*r).0 := b
        3u8
    })
}

fn main() {
    mut t = (box(1u8), 2u8)
    f(&mut t)
    print(t.1)
}
