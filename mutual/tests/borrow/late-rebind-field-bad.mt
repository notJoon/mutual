// A field reached through a view keeps the view fixed until the call.
struct P { p: u8 }

fn put(r: &mut u8, n: u8) { *r := n }

fn main() {
    mut a = P { p: 1 }
    mut b = P { p: 2 }
    mut v = &mut a
    put(&mut v.p, {
        v := &mut b
        9u8
    })
    print(a)
    print(b)
}
