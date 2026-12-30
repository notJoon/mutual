// A recursive call's result only protects what the final summary names.
struct D { a: u8, b: u8 }

fn f(d: &mut D, k: u8) -> &u8 {
    if k == 0 {
        &d.a
    } else {
        r = f(d, k - 1)
        d.b := 1
        print(*r)
        r
    }
}

fn main() {
    mut d = D { a: 1, b: 2 }
    print(*f(&mut d, 2))
}
