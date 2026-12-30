// An element reached through a view keeps the view fixed until the call.
fn put(r: &mut u8, n: u8) { *r := n }

fn main() {
    mut a = [1u8, 1]
    mut b = [2u8, 2]
    mut v = &mut a
    put(&mut v[0], {
        v := &mut b
        9u8
    })
    print(a)
    print(b)
}
