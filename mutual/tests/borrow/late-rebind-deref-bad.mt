// An explicit `&mut *v` argument keeps `v` fixed until the call.
fn put(r: &mut u8, n: u8) { *r := n }

fn main() {
    mut x = 1u8
    mut y = 2u8
    mut v = &mut x
    put(&mut *v, {
        v := &mut y
        9u8
    })
    print(x)
    print(y)
}
