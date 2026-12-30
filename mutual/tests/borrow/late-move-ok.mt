// An argument may move a field and refill it before the receiver is borrowed.
struct S { n: i32, b: Box<u8> }

impl S {
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut s = S { n: 1, b: box(2u8) }
    s.set({
        t = s.b
        print(unbox(t))
        s.b := box(4u8)
        3
    })
    print(s.n)
}
